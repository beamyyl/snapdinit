# snapd-dinit

snapd 2.78 (AUR `snapd` PKGBUILD) ported to run without systemd, tested on Artix + dinit.

Build/install: `makepkg -Csi` here, then `sudo dinitctl enable snapd && sudo dinitctl enable snapd-services`.
Always build with `-C`: the Go build directory is not rebuilt otherwise.

## How it works

- `0001-use-snapd-compat-tools.patch`: snapd execs `/usr/lib/snapd/compat/{systemctl,systemd-run,systemd-mount,systemd-detect-virt,journalctl}`
  instead of the systemd tools. It also moves transient units out of `/run/systemd/system`, because that directory makes software believe systemd is PID 1.
- `0002-compat-app-tracking-cgroup.patch`: without systemd, `snap run` skips the D-Bus transient-scope request. snap-confine then creates
  `/sys/fs/cgroup/<session>/snapd-compat/snap.<snap>.<app>-<uuid>.scope` (under the caller's elogind session cgroup, so logind and polkit still see the app as part of the login session; without that, GUI apps like snap-store get "polkit error: Authorization requires interaction" / 401 login-required when installing) and joins it, using the privileges it already has. Device cgroup filtering and refresh app-awareness keep working.
- `snapd-compat` (Python): emulates the systemctl subset snapd uses, working from the unit files snapd writes in `/etc/systemd/system`:
  - `.mount` units become plain `mount`/`umount`.
  - `.service` units get a per-service supervisor with restart policy, ExecStop/ExecStopPost, kill modes, a cgroup in `/sys/fs/cgroup/snapd-compat/<unit>` and logs in `/var/log/snapd-compat/*.jsonl` (read by `snap logs`).
  - `.timer` units with OnCalendar are supported at minute resolution.
  - Enable/disable uses the usual `*.wants` symlinks.
  - `snapd.service`/`snapd.socket` are forwarded to the host init (dinitctl, rc-service, sv or s6-rc).
- `0003-session-agent-no-idle-exit.patch`: the session agent (`snap userd --agent`) exits after 30 s idle, expecting socket
  activation to bring it back. It now only does that when it really was socket-activated.
- `systemctl --user` is handled by the same shim, driven by the user's `dinit --user` instance (turnstile):
  state is in `$XDG_RUNTIME_DIR/snapd-compat` and logs in `~/.local/state/snapd-compat`. There are no cgroups
  (they are not delegated to users), so processes are tracked by process group instead.
- dinit services, all run with `working-dir = /` like systemd. Some hooks rely on that: mesa-2604 uses `#!bin/sh`.
  - `snapd-mounts` mounts enabled snaps at boot.
  - `snapd` runs the daemon (standby disabled, because there is no socket activation).
  - `snapd-services` starts enabled snap services and timers at boot and stops them at shutdown.
  - user services in `/usr/lib/dinit.d/user` are started for every user through `boot.d`:
    - `snapd.session-agent` runs the agent;
    - `snapd-user-services` starts user daemons at login and stops them at logout.

- `snapd-polkit-agent`: turnstile runs the user's dinit, dbus and everything D-Bus activated from it (terminals such as ptyxis, and the apps
  started from them) in a separate logind session of class `background`. The desktop's polkit agent only covers the graphical session, so polkit
  could not ask for a password there. snap-store showed "Something went wrong", and snapd logged `polkit error: Authorization requires interaction`.
  An XDG autostart entry (`/etc/xdg/autostart/snapd-polkit-agent.desktop`) runs at graphical login. It must not set
  `X-GNOME-Autostart-Phase`: gnome-session 49+ silently skips such entries. It copies the display variables into the user dinit,
  which also lets `graphical.target` trigger under GNOME, and then starts the user service `snapd-polkit-agent`. That service runs polkit-gnome
  (or the KDE, MATE or LXQt agent) in turnstile's session.

## Limitations

- User daemons work, but snapd still gates them behind `snap set system experimental.user-daemons=true`, upstream as well.
- Socket-activated snap services (`.socket` units are marked active but nothing listens on them).
- Type=notify readiness and the watchdog (notify services are treated as simple).
- App Center's Manage page (installed apps / updates) shows "Something went wrong", because it also queries PackageKit,
  which Artix lacks. Explore, search and install work; use `snap list` / `sudo snap refresh`. Keep snap-store on
  `latest/stable` (held): `2/stable` doesn't pick up host GTK themes.

## Scripts (in the parent directory)

- `../install.sh [version]`: first-time setup. It installs the build dependencies, fetches the newest snapd release (or the given version), applies the patches, builds and installs the package, then enables and starts the dinit services.
- `../update.sh [version]`: does the same fetch, patch, build and install when a newer upstream release exists, then restarts snapd. `FORCE=1` rebuilds the current version. If a patch no longer applies, it stops before building and leaves the installed version alone. Patches are applied with `--fuzz=0`, so a hunk that drifted fails loudly instead of landing in the wrong place. `DRY_RUN=1` only checks whether the patches still apply.
- `../shellpath.sh add|remove|status`: `install.sh` runs `add`. It puts `/var/lib/snapd/snap/bin` on PATH in non-login shells too (new terminal tabs), which never read `/etc/profile.d/snapd.sh`. It handles bash (`/etc/bash/bashrc.d/snapd.bashrc`, or a block in `/etc/bash.bashrc`), zsh (`/etc/zsh/zshenv`), tcsh/csh (`/etc/csh.cshrc`), nushell (vendor autoload), xonsh (`/etc/xonsh/rc.d`) and elvish (the user's `rc.elv`, because elvish has no system rc). sh, dash, ksh and other POSIX shells use the packaged profile.d script at login, and fish uses the packaged vendor_conf.d file. Run `add` again after installing a new shell. Edits to shared files are marked blocks that `remove` (run by `uninstall.sh`) takes out again.
- `../uninstall.sh [-y] [--purge-home]`: removes every snap through snapd (apps first, then runtimes and bases, then the snapd snap), stops and disables the dinit services, removes the package, and cleans up what is left (`/var/lib/snapd`, `/var/snap`, `/snap`, compat logs and state, generated units). Users' `~/snap` is only deleted with `--purge-home` or when you answer yes at the prompt.

## GTK and cursor themes in snaps (`snapd-themes`)

Snaps can't see the host's `/usr/share/themes` or `~/.themes`. So any GTK theme that
gtk-common-themes doesn't ship falls back to light Adwaita: white title bars in
dark mode. Every desktop snap does search `/var/lib/snapd/desktop` (it's in
`XDG_DATA_DIRS`, and it's the same directory inside and outside the sandbox).

The `snapd-themes` boot service runs `/usr/lib/snapd/compat/snapd-theme-sync` once and exits; nothing stays in the background.
- It mirrors every GTK theme from `/usr/share/themes`, `/usr/local/share/themes` and each user's
  `~/.themes` and `~/.local/share/themes` into `/var/lib/snapd/desktop/themes`.
- It hard-links files when it can (no extra disk space; in-place edits show up immediately)
  and copies them otherwise.
- It follows symlinked theme dirs only into the owner's home, `/usr/share`, `/usr/local/share` or `/opt`.

- It also mirrors every cursor theme (any icon theme with a `cursors/` dir) from `/usr/share/icons`,
  `/usr/local/share/icons`, `~/.icons` and `~/.local/share/icons` into `/var/lib/snapd/desktop/icons/<name>`
  (only `cursors/` and `index.theme`). Each such dir carries a `.snapd-theme-sync` marker; dirs without it,
  such as snapd's own `hicolor`, are never touched.
- It always exits 0, and it skips the run if `/var/lib/snapd/desktop` is not writable.

The service has `depends-on = local.target`, so it starts only once every filesystem is mounted read-write.
This ordering is required. The first version had no dependencies and started at the very beginning of boot,
in parallel with Artix's `root-ro`, which remounts `/` read-only for fsck. A file open for writing on `/`
(the service's logfile and the copy) makes that remount fail with EBUSY. That took down
`early-prepare.target`, `fsck-root` and `system`, and the machine dropped into a recovery shell.
Any service that writes to disk needs at least `depends-on = local.target`.

Cursors need one more step: libXcursor and libwayland-cursor only search `XCURSOR_PATH`, not `XDG_DATA_DIRS`,
and the desktop extensions' `desktop-launch` resets `XCURSOR_PATH` to the runtime's own (often older) cursors.
`0004-snap-cursor-path.patch` makes snap-exec do two things for strictly confined apps:
- prepend `/var/lib/snapd/desktop/icons` to `XCURSOR_PATH`;
- append `/usr/lib/snapd/snap-cursor-path` as the last command-chain element. `/usr/lib/snapd` is the host's
  inside the sandbox, so this tiny sh helper puts the host mirror back in front after `desktop-launch`, then
  execs the app. It is skipped when the base has no `/bin/sh` (`base: bare`).

A newly added theme shows up after the next boot, or right away with `sudo /usr/lib/snapd/compat/snapd-theme-sync`.
`install.sh` enables the service. `update.sh` only refreshes the mirror once, and running at boot stays as you set it.
GTK4/libadwaita apps ignore GTK themes by design; they follow the dark-mode setting instead.
Snap apps that are already running need a restart to pick up a new cursor.
