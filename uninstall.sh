#!/bin/sh
# Completely remove snapd-dinit: every installed snap (apps, runtimes, bases,
# the snapd snap), their system data, the package and the compat layer's state.
#
#   ./uninstall.sh                 asks before doing anything
#   ./uninstall.sh -y              no questions (keeps users' ~/snap)
#   ./uninstall.sh --purge-home    also delete ~/snap of every user
#
# Run as your normal user; sudo is used where root is needed.
set -u

yes=0; purge_home=ask
for a in "$@"; do
    case "$a" in
        -y|--yes) yes=1 ;;
        --purge-home) purge_home=1 ;;
        --keep-home) purge_home=0 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) echo "uninstall.sh: unknown option $a" >&2; exit 2 ;;
    esac
done
[ "$(id -u)" -ne 0 ] || { echo "uninstall.sh: run as a normal user, not root" >&2; exit 1; }

ask() {  # ask "question" -> 0 for yes
    [ "$yes" = 1 ] && return 0
    printf '%s [y/N] ' "$1"; read -r r; case "$r" in [yY]*) return 0 ;; *) return 1 ;; esac
}

have_snapd=0
if command -v snap >/dev/null && sudo dinitctl is-started snapd >/dev/null 2>&1; then
    have_snapd=1
fi

echo "This removes snapd and ALL installed snaps:"
[ "$have_snapd" = 1 ] && snap list 2>/dev/null | awk 'NR>1 {print "  - " $1}'
ask "Continue?" || { echo "aborted"; exit 1; }

homes=$(awk -F: '$3 >= 1000 && $3 < 60000 && $6 != "" {print $6}' /etc/passwd)
if [ "$purge_home" = ask ]; then
    purge_home=0
    if [ "$yes" != 1 ]; then
        printf 'Also delete per-user snap data (~/snap) for all users? [y/N] '
        read -r r; case "$r" in [yY]*) purge_home=1 ;; esac
    fi
fi

# 1) per-user parts (only reachable for the current user's session)
dinitctl --user stop snapd-user-services >/dev/null 2>&1 || true
dinitctl --user stop snapd.session-agent >/dev/null 2>&1 || true
dinitctl --user stop snapd-polkit-agent >/dev/null 2>&1 || true

# 2) remove snaps through snapd so hooks, services, mounts and profiles are
#    cleaned up properly. Apps go first; bases/runtimes in use fail until their
#    users are gone, so repeat while progress is made; the snapd snap goes last.
if [ "$have_snapd" = 1 ]; then
    echo ">> removing snaps"
    while :; do
        left=$(snap list 2>/dev/null | awk 'NR>1 && $1 != "snapd" {print $1}')
        [ -n "$left" ] || break
        progress=0
        # non-base snaps first, then the rest
        for s in $(snap list 2>/dev/null | awk 'NR>1 && $1 != "snapd" && $6 !~ /base|core/ {print $1}') $left; do
            snap list "$s" >/dev/null 2>&1 || continue
            if sudo snap remove --purge "$s" >/dev/null 2>&1; then
                echo "   removed $s"; progress=1
            fi
        done
        if [ "$progress" = 0 ]; then
            echo "   could not remove: $left (left for snap-mgmt --purge)"
            break
        fi
    done
    sudo snap remove --purge snapd >/dev/null 2>&1 && echo "   removed snapd (snap)"
fi

# 3) services and package; the package's pre_remove runs snap-mgmt --purge,
#    which unmounts and deletes whatever snapd could not remove above
echo ">> removing the snapd-dinit package"
sudo dinitctl stop snapd-themes >/dev/null 2>&1 || true
sudo dinitctl stop snapd-services >/dev/null 2>&1 || true
sudo dinitctl stop snapd >/dev/null 2>&1 || true
sudo dinitctl stop snapd-mounts >/dev/null 2>&1 || true
for s in snapd-themes snapd-services snapd snapd-mounts; do sudo dinitctl disable "$s" >/dev/null 2>&1 || true; done
if pacman -Q snapd-dinit >/dev/null 2>&1; then
    sudo pacman -Rn --noconfirm snapd-dinit
fi

here=$(cd "$(dirname "$0")" && pwd)
[ -x "$here/shellpath.sh" ] && "$here/shellpath.sh" remove

# 4) leftovers (snap-mgmt only knows systemd's locations)
echo ">> cleaning up leftovers"
for m in $(awk '$2 ~ "^/var/lib/snapd|^/snap/|^/var/snap" {print $2}' /proc/mounts | sort -r); do
    sudo umount -l "$m" 2>/dev/null || true
done
sudo rm -rf /var/lib/snapd /var/snap /var/cache/snapd /var/log/snapd-compat \
    /var/log/dinit/snapd.log /var/log/dinit/snapd-mounts.log /var/log/dinit/snapd-services.log /var/log/dinit/snapd-themes.log \
    /run/snapd /run/snapd-compat /run/snapd.socket /run/snapd-snap.socket
[ -L /snap ] && sudo rm -f /snap
[ -d /snap ] && sudo rmdir /snap 2>/dev/null
sudo find /etc/systemd/system /etc/systemd/user -name 'snap[.-]*' -exec rm -rf {} + 2>/dev/null
sudo find /etc/systemd -depth -type d -empty -delete 2>/dev/null
for d in /sys/fs/cgroup/snapd-compat /sys/fs/cgroup/*/snapd-compat; do
    [ -d "$d" ] && sudo find "$d" -depth -type d -exec rmdir {} \; 2>/dev/null
done
sudo rm -rf /run/user/*/snapd-compat /run/user/*/snapd-session-agent.socket /run/user/*/snap.* 2>/dev/null
for h in $homes; do
    sudo rm -rf "$h/.local/state/snapd-compat"
    sudo find "$h/.config/systemd/user" -name 'snap.*' -exec rm -f {} + 2>/dev/null
    if [ "$purge_home" = 1 ] && [ -d "$h/snap" ]; then
        sudo rm -rf "$h/snap" && echo "   deleted $h/snap"
    fi
done

echo ">> snapd removed"
[ "$purge_home" = 1 ] || echo "   per-user data kept in ~/snap (delete it by hand if you don't need it)"
