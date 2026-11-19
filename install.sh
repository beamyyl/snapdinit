#!/bin/sh
# First-time install of snapd on a non-systemd Arch-based system (Artix + dinit):
# fetches the newest upstream snapd release (or the version given), applies the
# patches in pkg/, builds the package, installs it and enables the services.
#
#   ./install.sh           newest snapd release
#   ./install.sh 2.78      a specific version
#
# Run as your normal user; sudo is used where root is needed.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "install.sh: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "run as a normal user, not root"
command -v dinitctl >/dev/null || die "dinit not found (only dinit is supported by the service files)"

echo ">> installing build dependencies"
sudo pacman -S --needed --noconfirm base-devel git pacman-contrib go go-tools libseccomp libcap \
    xfsprogs python-docutils apparmor autoconf-archive m4 squashfs-tools python util-linux

# a polkit agent is needed for password prompts from snap-store / "snap install" without sudo
if ! ls /usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1 /usr/lib/polkit-kde-authentication-agent-1 \
        /usr/lib/mate-polkit/polkit-mate-authentication-agent-1 /usr/bin/lxqt-policykit-agent >/dev/null 2>&1; then
    sudo pacman -S --needed --noconfirm polkit-gnome
fi

if pacman -Qq | grep -qx snapd; then
    echo ">> a plain 'snapd' package is installed; it will be replaced by snapd-dinit"
fi

# fetch + patch + build + install (shared with update.sh)
FORCE=1 "$here/update.sh" "$@"

echo ">> enabling services"
sudo dinitctl enable snapd 2>/dev/null || sudo dinitctl start snapd
sudo dinitctl enable snapd-services 2>/dev/null || sudo dinitctl start snapd-services

# per-user agent: started automatically at every login via /usr/lib/dinit.d/user/boot.d;
# start it now too if this session already has a user dinit
if dinitctl --user list >/dev/null 2>&1; then
    dinitctl --user start snapd.session-agent >/dev/null 2>&1 || true
    dinitctl --user start snapd-user-services >/dev/null 2>&1 || true
    # polkit agent for turnstile's session (normally started by XDG autostart at login)
    if [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
        /usr/lib/snapd/compat/snapd-polkit-agent-login || true
    fi
fi

echo ">> adding snap apps to PATH for the installed shells"
"$here/shellpath.sh" add

echo ">> waiting for snapd"
sudo snap wait system seed.loaded

# host GTK + cursor themes for snap apps: synced once at every boot (after all
# filesystems are mounted read-write) and now
echo ">> making GTK and cursor themes available to snaps"
sudo dinitctl enable snapd-themes 2>/dev/null || sudo dinitctl restart snapd-themes

cat <<EOF

snapd is installed. Try:  sudo snap install hello-world && hello-world
Open a new terminal so /var/lib/snapd/snap/bin is in PATH (log out and back in
for app menu entries). Installed another shell later? Run $here/shellpath.sh add
Added a GTK or cursor theme? It reaches snaps at the next boot, or now with:
                          sudo /usr/lib/snapd/compat/snapd-theme-sync
Update later with:        $here/update.sh
EOF
