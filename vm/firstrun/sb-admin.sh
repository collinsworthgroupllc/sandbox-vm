#!/bin/bash
# sb-admin's first-login setup: installs Google Chrome and removes Thunderbird. sb-firstrun runs it
# in a terminal at sb-admin's desktop login while it has work left; sudo asks for the password you
# just set. The VM install can't remove Thunderbird: it's a snap, and snapd doesn't run then.
# When it finishes it records its own checksum in ~/.config/sb-firstrun/sb-admin.sha256, so it runs
# again only if it failed or this script changed. Safe to rerun.
#   sb-admin.sh --pending   lists what's left; exit 0 if anything is, 1 if not
#   sb-admin.sh             does it

set -euo pipefail

SELF="${BASH_SOURCE[0]}"
STAMP="$HOME/.config/sb-firstrun/sb-admin.sha256"
CHROME_PACKAGE="google-chrome-stable"

own_checksum() {
    sha256sum "$SELF" | cut -d' ' -f1
}

work_left() {
    [ "$(cat "$STAMP" 2>/dev/null)" != "$(own_checksum)" ]
}

# The network can still be coming up right after login; waits about a minute for an answer (any
# answer will do) from Google's download server.
wait_for_network() {
    local tries=0
    while :; do
        if curl -sS -o /dev/null --max-time 5 "https://dl.google.com/" 2>/dev/null; then
            return 0
        fi
        tries=$((tries + 1))
        if [ "$tries" -ge 12 ]; then
            echo "Error: no network connection (can't reach dl.google.com). Check the VM's network," \
                "then log in again or run: sb-firstrun --in-terminal"
            return 1
        fi
        echo "Waiting for the network..."
        sleep 5
    done
}

# Google Chrome from Google's .deb for this CPU (amd64 or arm64), which adds Google's apt
# repository, so it updates with the system. As root, and the first download is checked only by
# HTTPS (the risk, and why it's accepted: docs/tools.md, "Where the tools come from").
install_chrome() {
    local arch url deb_dir status=0
    if [ "$(dpkg-query -W -f '${db:Status-Status}' "$CHROME_PACKAGE" 2>/dev/null)" = installed ]; then
        echo "Google Chrome is already installed (it updates with: sudo apt update && sudo apt upgrade)"
        return 0
    fi
    arch="$(dpkg --print-architecture)"
    case "$arch" in
        amd64|arm64) ;;
        *)
            echo "Google Chrome has no Linux build for this VM's CPU ($arch), so it's skipped"
            return 0 ;;
    esac
    url="https://dl.google.com/linux/direct/google-chrome-stable_current_$arch.deb"
    echo "== Google Chrome ($url)"
    deb_dir="$(mktemp -d)"
    # Readable by apt's _apt user, which reads local packages
    chmod 755 "$deb_dir"
    curl -fL --progress-bar -o "$deb_dir/google-chrome.deb" "$url" \
        && sudo apt-get install -y "$deb_dir/google-chrome.deb" || status=$?
    rm -rf "$deb_dir"
    if [ "$status" -ne 0 ]; then
        echo "Error: installing Google Chrome failed (exit $status, see above)"
    fi
    return "$status"
}

# Thunderbird's snap, from the full desktop's ISO. Its apt package went during the install
# (system-setup.sh). A VM from the Ubuntu ISO (Apple silicon ARM) never had it.
remove_thunderbird() {
    command -v snap >/dev/null || return 0
    # Right after the first boot snapd may still be setting itself up
    sudo snap wait system seed.loaded || return 1
    if ! snap list thunderbird >/dev/null 2>&1; then
        return 0
    fi
    echo "== Removing Thunderbird"
    if ! sudo snap remove --purge thunderbird; then
        echo "Error: removing Thunderbird failed (see above)"
        return 1
    fi
}

if [ "${1:-}" = --pending ]; then
    if work_left; then
        echo "install Google Chrome, remove Thunderbird"
        exit 0
    fi
    exit 1
fi

wait_for_network
# Package lists from the install may be out of date by now; a failure here (e.g. one repository
# down) isn't fatal, the install below says if something can't be found
sudo apt-get update || echo "Warning: apt-get update reported errors (see above)"
# Both, even if the first fails; then fail if either did, so this retries at the next login
status=0
install_chrome || status=1
remove_thunderbird || status=1
if [ "$status" -ne 0 ]; then
    exit 1
fi
mkdir -p "$(dirname "$STAMP")"
own_checksum > "$STAMP"
echo "Google Chrome is installed, and Thunderbird is gone."
