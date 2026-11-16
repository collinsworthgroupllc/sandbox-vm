#!/bin/sh
# Installs the sandbox's files into a new VM. user-data's late-commands run it as root in the
# installer (outside the new system, which is mounted at /target), once the accounts exist and
# openssh-server is installed:
#   sh /run/sb-seed/sb/install-into-target.sh /target
# It reads the files next to it: the seed disc's sb/ directory, which host/common/render-seed.py fills
# with the repo's vm/ directory plus the VM's settings (sb/etc/*.conf) and the host's SSH public
# keys (sb/authorized_keys). MANIFEST below lists every file it installs and where; if any is
# missing it installs nothing and stops the install, rather than leaving a VM with a piece missing.
# To add a file to the VM, add it to vm/ and a line to MANIFEST, and add it to verify-vm's
# INSTALLED_PROGRAMS or INSTALLED_FILES (tests/test-install-lists.sh). (The files agent-net writes
# itself are written by `agent-net install`, which system-setup.sh runs next: docs/firewall.md,
# "Files and logs", lists them.)
#
#   install-into-target.sh --list   prints the manifest's files (relative to sb/), one per line
#
# Plain sh, not bash: the installer runs it with sh, and the seed disc doesn't keep execute bits.

set -eu

# MODE  FILE ON THE SEED (under sb/)    WHERE IN THE VM
MANIFEST='
0755  agent-net                      /usr/local/bin/agent-net
0755  llm-proxy                      /usr/local/bin/llm-proxy
0755  firstrun/sb-firstrun           /usr/local/bin/sb-firstrun
0755  verify-vm.sh                   /usr/local/bin/verify-vm
0755  system-setup.sh                /usr/local/lib/sandbox-vm/system-setup.sh
0755  dev-tools-system.sh            /usr/local/lib/sandbox-vm/dev-tools-system.sh
0755  dev-tools-user.sh              /usr/local/lib/sandbox-vm/dev-tools-user.sh
0755  dev-tools-claude.sh            /usr/local/lib/sandbox-vm/dev-tools-claude.sh
0755  dev-tools-codex.sh             /usr/local/lib/sandbox-vm/dev-tools-codex.sh
0755  dev-tools-grok.sh              /usr/local/lib/sandbox-vm/dev-tools-grok.sh
0755  dev-tools-jetbrains.sh         /usr/local/lib/sandbox-vm/dev-tools-jetbrains.sh
0755  dev-tools-android.sh           /usr/local/lib/sandbox-vm/dev-tools-android.sh
0755  auto-resize.sh                 /usr/local/lib/sandbox-vm/auto-resize.sh
0755  screensave.sh                  /usr/local/lib/sandbox-vm/screensave.sh
0755  panel-launchers.sh             /usr/local/lib/sandbox-vm/panel-launchers.sh
0644  netrule.py                     /usr/local/lib/sandbox-vm/netrule.py
0644  llm-proxy.conf                 /usr/local/lib/sandbox-vm/llm-proxy.conf
0644  llm-proxy-forward.conf         /usr/local/lib/sandbox-vm/llm-proxy-forward.conf
0644  sb-llm-proxy.service           /etc/systemd/system/sb-llm-proxy.service
0644  tool-set-lib.sh                /usr/local/lib/sandbox-vm/tool-set-lib.sh
0644  firstrun/sb-admin.sh           /usr/local/lib/sandbox-vm/firstrun/sb-admin.sh
0644  firstrun/sb-agent.sh           /usr/local/lib/sandbox-vm/firstrun/sb-agent.sh
0644  sb-firstrun.desktop            /etc/xdg/autostart/sb-firstrun.desktop
0644  auto-resize.desktop            /etc/xdg/autostart/sb-auto-resize.desktop
0644  screensave.desktop             /etc/xdg/autostart/sb-screensave.desktop
0644  panel-launchers.desktop        /etc/xdg/autostart/sb-panel-launchers.desktop
0644  etc/sb-dev-tools.conf          /etc/sb-dev-tools.conf
0644  etc/sb-vm.conf                 /etc/sb-vm.conf
0644  etc/sb-agent-net.conf          /etc/sb-agent-net.conf
0644  etc/sb-agent-net-detected.conf /var/lib/sb-agent-net/detected.conf
'
# Installed for both accounts as ~/.ssh/authorized_keys (mode 0600, owned by the account)
AUTHORIZED_KEYS="authorized_keys"
USERS="sb-admin sb-agent"
# Key-only SSH, with no agent, X11 or Unix-socket forwarding. sshd keeps the first value it reads
# for each setting, and reads the drop-ins in name order, so 10- wins over later ones such as
# cloud-init's 50-cloud-init.conf (and over sshd_config's own X11Forwarding yes).
SSHD_DROP_IN="/etc/ssh/sshd_config.d/10-sandbox.conf"

die() {
    echo "install-into-target.sh: $*" >&2
    exit 1
}

# The manifest without its blank lines
manifest_lines() {
    printf '%s\n' "$MANIFEST" | grep -v '^[[:space:]]*$'
}

list_files() {
    manifest_lines | while read -r mode file dest; do
        echo "$file"
    done
    echo "$AUTHORIZED_KEYS"
}

# Every file the manifest needs must be on the seed; names all the missing ones at once
check_seed() {
    missing=$(list_files | while read -r file; do
        if [ ! -f "$SEED_DIR/$file" ]; then
            echo "  $file"
        fi
    done)
    if [ -n "$missing" ]; then
        die "these files are missing from $SEED_DIR (the seed disc's sb/ directory), so the VM" \
            "wouldn't work; nothing was installed. Rebuild the seed with setup.sh:
$missing"
    fi
}

install_manifest() {
    manifest_lines | while read -r mode file dest; do
        mkdir -p "$TARGET$(dirname "$dest")"
        install -m "$mode" "$SEED_DIR/$file" "$TARGET$dest"
        echo "  $dest ($mode)"
    done
}

install_sshd_drop_in() {
    mkdir -p "$TARGET$(dirname "$SSHD_DROP_IN")"
    printf '%s\n' \
        "# Written by install-into-target.sh at install: SSH logins with a key only, never as root." \
        "# The first value sshd reads wins, and this file comes before the others in sshd_config.d." \
        "PasswordAuthentication no" \
        "KbdInteractiveAuthentication no" \
        "PermitRootLogin no" \
        "# No forwarding of the host's SSH agent (its keys, e.g. for GitHub), X display or Unix sockets" \
        "# into the VM, whatever the SSH client's config asks for: any sb-agent process could use them." \
        "# TCP forwarding stays (ssh -R 5037:127.0.0.1:5037 reaches the host's adb server)." \
        "AllowAgentForwarding no" \
        "X11Forwarding no" \
        "AllowStreamLocalForwarding no" > "$TARGET$SSHD_DROP_IN"
    chmod 0644 "$TARGET$SSHD_DROP_IN"
    echo "  $SSHD_DROP_IN (0644)"
}

# The accounts come from earlier late-commands; checked before anything is installed
check_homes() {
    for user in $USERS; do
        [ -d "$TARGET/home/$user" ] || die "/home/$user is missing in $TARGET; the late-commands" \
            "that create the accounts must run before this one. Nothing was installed."
    done
}

install_authorized_keys() {
    if ! grep -q '[^[:space:]]' "$SEED_DIR/$AUTHORIZED_KEYS"; then
        echo "  Warning: $AUTHORIZED_KEYS on the seed is empty, so nobody can log in over SSH until" \
            "a public key is added to ~/.ssh/authorized_keys in the VM"
    fi
    for user in $USERS; do
        home="/home/$user"
        install -d -m 0700 "$TARGET$home/.ssh"
        install -m 0600 "$SEED_DIR/$AUTHORIZED_KEYS" "$TARGET$home/.ssh/authorized_keys"
        # By name, so in the new system (its /etc/passwd), not the installer's
        chroot "$TARGET" chown -R "$user:$user" "$home/.ssh"
        echo "  $home/.ssh/authorized_keys (0600, $user)"
    done
}

SEED_DIR=$(cd "$(dirname "$0")" && pwd -P)

case "${1:-}" in
    --list)
        list_files
        exit 0 ;;
    -h|--help)
        # The comment at the top, up to its first blank line
        sed -n '2,/^$/p' "$0"
        exit 0 ;;
    "")
        die "usage: sh install-into-target.sh /target (the new system's root, in the installer)" ;;
esac
[ $# -eq 1 ] || die "usage: sh install-into-target.sh /target (the new system's root, in the installer)"
TARGET=$(cd "$1" 2>/dev/null && pwd -P) || die "$1 doesn't exist (it should be the new system's root, /target)"
# In a running VM this would overwrite the firewall rules and settings with the seed's. "//" too:
# bash's pwd -P keeps it as it is
if [ "$TARGET" = / ] || [ "$TARGET" = // ]; then
    die "this installs a new VM's files from its seed disc, into the installer's /target; it" \
        "won't install over the running system. To update a script in a VM, copy it into place" \
        "with sudo install."
fi
[ -d "$TARGET/etc" ] || die "$TARGET doesn't look like the new system's root (no $TARGET/etc)"

# New directories 0755 (only root can write), whatever the installer's umask; install -m sets each
# file's own mode
umask 022
check_seed
check_homes
echo "Installing the sandbox's files from $SEED_DIR into $TARGET:"
install_manifest
install_sshd_drop_in
install_authorized_keys
echo "Done."
