#!/bin/sh
# Completely remove snapd-dinit on Gentoo: every installed snap (apps, runtimes,
# bases, the snapd snap), their system data, the installed files and the compat
# layer's state.
#
#   ./uninstall-gentoo.sh                 asks before doing anything
#   ./uninstall-gentoo.sh -y              no questions (keeps users' ~/snap)
#   ./uninstall-gentoo.sh --purge-home    also delete ~/snap of every user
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
        *) echo "uninstall-gentoo.sh: unknown option $a" >&2; exit 2 ;;
    esac
done
[ "$(id -u)" -ne 0 ] || { echo "uninstall-gentoo.sh: run as a normal user, not root" >&2; exit 1; }

ask() {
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

# 2) remove snaps through snapd
if [ "$have_snapd" = 1 ]; then
    echo ">> removing snaps"
    while :; do
        left=$(snap list 2>/dev/null | awk 'NR>1 && $1 != "snapd" {print $1}')
        [ -n "$left" ] || break
        progress=0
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

# 3) stop/disable services and remove installed files
echo ">> stopping services and removing snapd-dinit"
sudo dinitctl stop snapd-themes >/dev/null 2>&1 || true
sudo dinitctl stop snapd-services >/dev/null 2>&1 || true
sudo dinitctl stop snapd >/dev/null 2>&1 || true
sudo dinitctl stop snapd-mounts >/dev/null 2>&1 || true
for s in snapd-themes snapd-services snapd snapd-mounts; do
    sudo dinitctl disable "$s" >/dev/null 2>&1 || true
done

if [ -x /usr/lib/snapd/snap-mgmt ]; then
    sudo /usr/lib/snapd/snap-mgmt --purge || true
fi

state_dir="/var/lib/snapd-dinit"
if [ -f "$state_dir/manifest" ]; then
    while IFS= read -r f; do
        [ -n "$f" ] && sudo rm -f "$f"
    done < "$state_dir/manifest"
    sudo rm -rf "$state_dir"
fi

here=$(cd "$(dirname "$0")" && pwd)
[ -x "$here/shellpath.sh" ] && "$here/shellpath.sh" remove

# 4) leftovers
echo ">> cleaning up leftovers"
for m in $(awk '$2 ~ "^/var/lib/snapd|^/snap/|^/var/snap" {print $2}' /proc/mounts | sort -r); do
    sudo umount -l "$m" 2>/dev/null || true
done
sudo rm -rf /var/lib/snapd /var/snap /var/cache/snapd /var/log/snapd-compat \
    /var/log/dinit/snapd.log /var/log/dinit/snapd-mounts.log /var/log/dinit/snapd-services.log /var/log/dinit/snapd-themes.log \
    /run/snapd /run/snapd-compat /run/snapd.socket /run/snapd-snap.socket
[ -L /snap ] && sudo rm -f /snap
[ -d /snap ] && sudo rmdir /snap 2>/dev/null || true

if [ "$purge_home" = 1 ]; then
    for h in $homes; do
        [ -d "$h/snap" ] && sudo rm -rf "$h/snap"
    done
fi

echo ">> snapd-dinit removed"
