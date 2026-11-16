#!/bin/bash
# System-wide developer tools (apt packages), and the AI desktop apps, which only sb-agent can run.
# Needs root; safe to rerun. Runs at install time from system-setup.sh. After changing it or
# /etc/sb-dev-tools.conf, copy the new version into the VM and, as sb-admin, run:
#   sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh
# With VSCODE, CURSOR, CODEX or CLAUDE set in /etc/sb-dev-tools.conf, also installs VS Code, Cursor,
# the ChatGPT desktop app (Codex) or the Claude desktop app from their vendors' packages, for this
# VM's CPU (amd64 or arm64).
# Per-user tools for sb-agent are in dev-tools-user.sh (nvm + Node.js, Podman socket) and the
# optional dev-tools-<set>.sh scripts, which sb-firstrun runs at sb-agent's desktop login.

set -euo pipefail

SELF="/usr/local/lib/sandbox-vm/dev-tools-system.sh"
CONF="/etc/sb-dev-tools.conf"
AGENT_USER="sb-agent"
ADMIN_USER="sb-admin"

PACKAGES=(
    # Build tools (Java comes from SDKMAN in dev-tools-android.sh; SDKMAN needs curl, zip and unzip)
    git curl wget unzip zip tar jq tree htop

    # Network tools
    net-tools            # netstat, ifconfig, route
    iproute2             # ip, ss
    netcat-openbsd       # nc
    telnet
    bind9-dnsutils       # nslookup, dig, host
    iputils-ping
    traceroute
    mtr-tiny
    whois
    tcpdump
    nmap

    # Containers: rootless Podman for sb-agent (its Docker API socket is enabled in dev-tools-user.sh)
    podman
    podman-docker        # `docker` command that runs podman
    docker-compose-v2    # `docker compose`, talks to podman's Docker API socket
    buildah skopeo       # build and copy images
    uidmap passt         # rootless user namespaces and networking

    # Android emulator and JetBrains Toolbox runtime libraries
    libpulse0 libgl1 libnss3 libfuse2t64

    # Checks in the VM: kvm-ok (can emulators use KVM?), glxinfo (verify-vm's display check)
    cpu-checker          # kvm-ok
    mesa-utils           # glxinfo

    # gpg: checks the key of Anthropic's apt repository (the Claude desktop app)
    gnupg
)

# --- Optional desktop apps (switched on in /etc/sb-dev-tools.conf) ---
# VS Code, Cursor, the ChatGPT desktop app (which has Codex) and the Claude desktop app are Electron
# apps. Their Chromium sandbox needs root to set up on Ubuntu (an AppArmor profile or a setuid
# helper), and their vendors ship them for Linux as .deb packages, so they're installed here rather
# than per user like the other optional sets. Each comes with its vendor's apt repository, so they
# update with the system (sudo apt update && sudo apt upgrade). Turning one off doesn't uninstall
# it.
# Each entry: the dev-tools.conf setting, the package, the command it puts in /usr/bin.
AI_APPS=(
    # Covered by Ubuntu's own AppArmor profile, /etc/apparmor.d/code
    "VSCODE code code"
    # Its chrome-sandbox is setuid root
    "CURSOR cursor cursor"
    # ~500 MB download, ~1.6 GB installed; brings its own AppArmor profile. The Codex CLI is
    # per-user, in dev-tools-codex.sh.
    "CODEX chatgpt chatgpt"
    # In beta. ~180 MB download, ~640 MB installed, plus QEMU, a recommended package that its Cowork
    # mode needs; brings its own AppArmor profile. Claude Code is per-user, in dev-tools-claude.sh.
    "CLAUDE claude-desktop claude-desktop"
)

# The Claude desktop app's apt repository, and its signing key's fingerprint, from Anthropic's docs:
# https://code.claude.com/docs/en/desktop-linux
CLAUDE_REPO="https://downloads.claude.ai/claude-desktop"
CLAUDE_KEY_FPR="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
CLAUDE_KEYRING="/usr/share/keyrings/claude-desktop-archive-keyring.asc"
CLAUDE_SOURCES="/etc/apt/sources.list.d/claude-desktop.list"

# app_url PACKAGE ARCH: the vendor's download URL for PACKAGE on this CPU (dpkg architecture); fails
# if the vendor has no Linux build for it
app_url() {
    case "$1/$2" in
        code/amd64) echo "https://update.code.visualstudio.com/latest/linux-deb-x64/stable" ;;
        code/arm64) echo "https://update.code.visualstudio.com/latest/linux-deb-arm64/stable" ;;
        cursor/amd64) echo "https://api2.cursor.sh/updates/download/golden/linux-x64-deb/cursor/latest" ;;
        cursor/arm64) echo "https://api2.cursor.sh/updates/download/golden/linux-arm64-deb/cursor/latest" ;;
        chatgpt/amd64|chatgpt/arm64)
            echo "https://persistent.oaistatic.com/codex-app-prod/linux/deb/latest/chatgpt_$2.deb" ;;
        # Its apt repository, not a .deb: install_deb adds it
        claude-desktop/amd64|claude-desktop/arm64) echo "$CLAUDE_REPO/apt/stable" ;;
        *) return 1 ;;
    esac
}

# package_on_disk PACKAGE: succeeds if PACKAGE's files are installed, also when its install failed
# part-way (unpacked, half-configured, ...): its app can run then too
package_on_disk() {
    case "$(dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null)" in
        installed|unpacked|half-configured|half-installed|triggers-awaited|triggers-pending) return 0 ;;
    esac
    return 1
}

# add_claude_repo: registers Anthropic's apt repository, as its docs do, so apt checks the package's
# signature from the first install on. The key comes from the same server, so it's used only if it's
# exactly the one key those docs give the fingerprint of: apt would trust any key in the file.
add_claude_repo() {
    local key_dir fingerprints="" status=0
    key_dir="$(mktemp -d)" || return 1
    if curl -fsSL -o "$key_dir/key.asc" "$CLAUDE_REPO/key.asc"; then
        # gpg prints a key's pub record, then any revoker (rvk) records, then the key's fingerprint
        # (fpr). Each subkey's fingerprint follows its sub record. Only the first fpr after each pub
        # counts, and the file must hold exactly one pub record. So the published key passes with a
        # subkey, and a file that also holds another key is refused, with or without a revoker.
        fingerprints="$(GNUPGHOME="$key_dir" gpg --show-keys --with-colons "$key_dir/key.asc" \
            2>/dev/null | awk -F: '
                $1 == "pub" { keys++; want = 1 }
                $1 == "sub" || $1 == "ssb" { want = 0 }
                $1 == "fpr" && want { print $10; want = 0 }
                END { if (keys != 1) print "keys: " keys }')" ||
            fingerprints=""
    fi
    if [ "$fingerprints" != "$CLAUDE_KEY_FPR" ]; then
        echo "Warning: couldn't download Anthropic's signing key, or it isn't the expected one" \
            "($CLAUDE_KEY_FPR), so the Claude desktop app isn't installed"
        rm -rf "$key_dir"
        return 1
    fi
    install -m 0644 "$key_dir/key.asc" "$CLAUDE_KEYRING" || status=$?
    rm -rf "$key_dir"
    [ "$status" -eq 0 ] || return "$status"
    echo "deb [arch=amd64,arm64 signed-by=$CLAUDE_KEYRING] $CLAUDE_REPO/apt/stable stable main" \
        > "$CLAUDE_SOURCES" || return 1
    if ! apt-get update; then
        echo "Warning: apt-get update reported errors (a vendor repository in /etc/apt/sources.list.d?)"
    fi
}

# install_deb PACKAGE URL: installs PACKAGE from the .deb at URL, or upgrades it from its repository
# once it's installed. As root, and the first download is checked only by HTTPS: vendors publish no
# fixed checksum for "latest" (the risk, and why it's accepted: docs/tools.md, "Where the tools come
# from"). The Claude desktop app is the exception: its signed repository is added first.
install_deb() {
    local package="$1" url="$2" deb_dir status=0
    case "$(dpkg-query -W -f '${db:Status-Want} ${db:Status-Status}' "$package" 2>/dev/null)" in
        "hold installed")
            echo "$package is held (apt-mark hold), so it isn't upgraded"
            return 0 ;;
        *" installed")
            # The package's repository was in the apt-get update above
            apt-get install -y --only-upgrade "$package"
            return ;;
    esac
    if [ "$package" = claude-desktop ]; then
        add_claude_repo && apt-get install -y "$package"
        return
    fi
    deb_dir="$(mktemp -d)"
    # Readable by apt's _apt user, which reads local packages
    chmod 755 "$deb_dir"
    curl -fsSL -o "$deb_dir/$package.deb" "$url" && apt-get install -y "$deb_dir/$package.deb" || status=$?
    rm -rf "$deb_dir"
    return "$status"
}

# --- AI apps only for sb-agent ---
# These apps run AI agents. sb-admin has sudo and sb-agent's firewall doesn't apply to it, so they
# must never run as sb-admin. Each app's install directory is made root:sb-agent 0750 with
# dpkg-statoverride (dpkg keeps that through upgrades), so only sb-agent and root can start it, and
# its menu entries are hidden from sb-admin.
# (Never delete the sb-agent group while an override names it: dpkg would then fail. Remove the
# override first: sudo dpkg-statoverride --remove DIR.)

# Reads `dpkg -S` lines ("pkg1, pkg2:amd64: /path") and prints each package name, without its
# architecture
package_names() {
    sed 's/: .*//' | tr ',' '\n' | sed 's/^ *//; s/:.*//'
}

# owned_only_by PACKAGE DIR: succeeds if DIR is one of PACKAGE's files and no other package has
# anything in it, so restricting DIR can't lock sb-admin out of something else (a shared directory
# such as /usr/lib/x86_64-linux-gnu has many owners)
owned_only_by() {
    local package="$1" dir="$2" owners
    dpkg -S "$dir" >/dev/null 2>&1 || return 1
    owners="$( { dpkg -S "$dir" "$dir/*" 2>/dev/null || true; } | package_names | sort -u)"
    [ "$owners" = "$package" ]
}

# PACKAGE's menu entries: its .desktop files in /usr/share/applications
package_desktop_files() {
    dpkg -L "$1" 2>/dev/null | grep -E '^/usr/share/applications/[^/]+\.desktop$' || true
}

# The commands PACKAGE's menu entries start (the first word of each Exec= line, after an env and
# its VAR=value words), as paths
desktop_commands() {
    local file command
    while IFS= read -r file; do
        command="$(sed -n 's/^Exec=//p' "$file" 2>/dev/null | head -n 1)"
        command="$(sed -E 's/^env( +[A-Za-z_][A-Za-z0-9_]*=[^ ]*)* +//' <<< "$command")"
        command="${command%% *}"
        command="${command//\"/}"
        case "$command" in
            "") ;;
            /*) echo "$command" ;;
            *) echo "/usr/bin/$command" ;;
        esac
    done < <(package_desktop_files "$1")
}

# app_dir PACKAGE COMMAND: prints the directory PACKAGE keeps its app in, e.g. /usr/share/code for
# VS Code: the directory right under /usr/share, /usr/lib or /opt that /usr/bin/COMMAND (or the
# command one of its menu entries starts) leads to, if only PACKAGE owns it
app_dir() {
    local package="$1" command="$2" candidate real top rest dir
    local candidates=("/usr/bin/$command")
    while IFS= read -r candidate; do
        candidates+=("$candidate")
    done < <(desktop_commands "$package")
    for candidate in "${candidates[@]}"; do
        real="$(readlink -f "$candidate" 2>/dev/null)" || continue
        for top in /usr/share /usr/lib /opt; do
            case "$real" in
                "$top"/*/*)
                    rest="${real#"$top"/}"
                    dir="$top/${rest%%/*}"
                    if owned_only_by "$package" "$dir"; then
                        echo "$dir"
                        return 0
                    fi ;;
            esac
        done
    done
    return 1
}

# restrict_dir DIR: makes DIR root:sb-agent 0750 for good (dpkg-statoverride), unless it already is
restrict_dir() {
    local dir="$1" current
    if current="$(dpkg-statoverride --list "$dir")"; then
        if [ "$current" = "root $AGENT_USER 750 $dir" ]; then
            echo "$dir is already only for $AGENT_USER ($current)"
            return 0
        fi
        echo "Warning: $dir already has another dpkg-statoverride ($current), so it's left as it is." \
            "To make it only for $AGENT_USER: sudo dpkg-statoverride --remove $dir, then run: sudo $SELF"
        return 1
    fi
    dpkg-statoverride --update --add root "$AGENT_USER" 0750 "$dir" || return 1
    echo "$dir is now only for $AGENT_USER (root:$AGENT_USER, 0750)"
}

# admin_dirs HOME SUBDIR...: makes each SUBDIR of sb-admin's HOME (in order) that's missing, owned
# by sb-admin
admin_dirs() {
    local home="$1" sub
    shift
    for sub in "$@"; do
        if [ ! -d "$home/$sub" ]; then
            mkdir -m 0700 "$home/$sub" || return 1
            chown "$ADMIN_USER:$ADMIN_USER" "$home/$sub" || return 1
        fi
    done
}

# write_hidden_entry FILE NAME: a menu entry for NAME that hides the system's entry of the same file
# name (Hidden=true), written fresh rather than edited so an app update can't bring it back
write_hidden_entry() {
    local file="$1" name="$2" content
    content="# Written by $SELF: $name runs AI agents, so it's only for $AGENT_USER
# (its install directory is root:$AGENT_USER 0750, see: dpkg-statoverride --list). This hides it
# from $ADMIN_USER's menu.
[Desktop Entry]
Type=Application
Name=$name
Exec=false
Hidden=true"
    if [ ! -L "$file" ] && [ "$(cat "$file" 2>/dev/null)" = "$content" ]; then
        return 0
    fi
    rm -f "$file"
    printf '%s\n' "$content" > "$file" || return 1
    chmod 0644 "$file" || return 1
    chown "$ADMIN_USER:$ADMIN_USER" "$file" || return 1
    echo "Hid $name from $ADMIN_USER's menu ($file)"
}

# hide_from_admin PACKAGE: hides each of PACKAGE's menu entries in sb-admin's menu
hide_from_admin() {
    local package="$1" home file name
    home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
    if [ -z "$home" ] || [ ! -d "$home" ]; then
        echo "No $ADMIN_USER home directory, so there's no menu to hide $package from"
        return 0
    fi
    admin_dirs "$home" .local .local/share .local/share/applications || return 1
    while IFS= read -r file; do
        name="$(sed -n 's/^Name=//p' "$file" 2>/dev/null | head -n 1)"
        write_hidden_entry "$home/.local/share/applications/$(basename "$file")" "${name:-$package}" \
            || return 1
    done < <(package_desktop_files "$package")
}

# restrict_to_agent PACKAGE COMMAND: only sb-agent can run PACKAGE's app, and sb-admin's menu
# doesn't show it
restrict_to_agent() {
    local package="$1" command="$2" dir
    if ! getent group "$AGENT_USER" >/dev/null; then
        echo "Warning: there's no $AGENT_USER group, so $package can't be made only for $AGENT_USER"
        return 1
    fi
    if ! dir="$(app_dir "$package" "$command")"; then
        echo "Warning: couldn't find the directory $package keeps its app in (from /usr/bin/$command" \
            "or its menu entries, under /usr/share, /usr/lib or /opt and owned only by $package)," \
            "so it isn't restricted to $AGENT_USER"
        return 1
    fi
    restrict_dir "$dir" || return 1
    hide_from_admin "$package"
}

main() {
    local app setting package command url restricted_failed=()
    if [ "$(id -u)" -ne 0 ]; then
        echo "Run as root: sudo $SELF"
        exit 1
    fi
    set -x
    export DEBIAN_FRONTEND=noninteractive

    # A vendor repository added by an optional app below can start failing (e.g. an expired key);
    # don't let that stop the rest. apt-get install fails if a package really can't be found.
    if ! apt-get update; then
        echo "Warning: apt-get update reported errors (a vendor repository in /etc/apt/sources.list.d?)"
    fi
    apt-get install -y "${PACKAGES[@]}"

    # podman-docker prints "Emulate Docker CLI using podman" on every docker command unless this exists
    mkdir -p "/etc/containers"
    touch "/etc/containers/nodocker"

    # Defaults for a conf without them; read below through AI_APPS' setting names (${!setting})
    # shellcheck disable=SC2034
    CLAUDE=false CODEX=false VSCODE=false CURSOR=false
    if [ -f "$CONF" ]; then
        # shellcheck source=/dev/null
        . "$CONF"
    fi
    ARCH="$(dpkg --print-architecture)"

    for app in "${AI_APPS[@]}"; do
        read -r setting package command <<< "$app"
        [ "${!setting}" = true ] || continue
        if ! url="$(app_url "$package" "$ARCH")"; then
            echo "$package has no Linux build for this VM's CPU ($ARCH), so it's skipped"
            continue
        fi
        # Optional, so a failed download doesn't fail the VM install
        if ! install_deb "$package" "$url"; then
            echo "Warning: installing $package failed; to retry, as sb-admin run: sudo $SELF"
        fi
    done

    # Every one that's installed, also one turned off since, installed by hand, or whose install
    # failed part-way
    for app in "${AI_APPS[@]}"; do
        read -r setting package command <<< "$app"
        if package_on_disk "$package" && ! restrict_to_agent "$package" "$command"; then
            restricted_failed+=("$package")
        fi
    done
    if [ "${#restricted_failed[@]}" -gt 0 ]; then
        echo "Warning: sb-admin can still run ${restricted_failed[*]} (see above). Never run AI apps" \
            "as sb-admin: it has sudo and sb-agent's firewall doesn't apply to it. Use sb-agent."
    fi
}

main "$@"
