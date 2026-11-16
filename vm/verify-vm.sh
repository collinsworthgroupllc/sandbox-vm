#!/bin/bash
# Checks that a sandbox VM is set up correctly: what the install put in place, the accounts and SSH,
# hardware, display, KVM, network, sb-agent's firewall, the LLM proxy, containers, the agents'
# sandboxes, the first-run setup, the AI apps being only for sb-agent, and the optional tool sets
# that are enabled.
# It knows from /etc/sb-vm.conf what a VM on a Mac (UTM) doesn't have: KVM, and 3D acceleration, as
# setup.sh gives it a display card without GL.
# Read-only apart from a tiny test container image, which it removes again.
#
# From the host, ./setup.sh --verify NAME runs it as both accounts. Or run it in the VM's desktop, in
# a new terminal (not with sudo):
#   as sb-admin: system checks, and that sb-admin can't run the AI apps; run sudo -v first
#                (sudo -v && verify-vm) so it also runs the checks that need root
#   as sb-agent: system checks, the firewall test and the developer tools (after sb-agent's
#                first-run setup has finished)
#
# Usage: verify-vm [--emulators]
#   --emulators   also boot each Android emulator headless (a few minutes each). From the host:
#                 ./setup.sh --verify NAME --emulators


set -uo pipefail

# Ranges such as [0-9] must mean ASCII: in a UTF-8 locale they also match ², ٣ and é. Only this shell
# changes, as LC_COLLATE isn't exported; LC_ALL would override it, so its value moves to LANG.
if [ -n "${LC_ALL:-}" ]; then export LANG="$LC_ALL"; unset LC_ALL; fi
LC_COLLATE=C

BOOT_EMULATORS=false
for arg in "$@"; do
    case "$arg" in
        --emulators) BOOT_EMULATORS=true ;;
        -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (see --help)"; exit 2 ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then
    echo "Run verify-vm without sudo, as sb-admin and as sb-agent: it checks the account it runs as. As sb-admin, run sudo -v first so it can also run the checks that need root."
    exit 2
fi
ME="$(id -un)"
ARCH="$(uname -m)"

# --- Where the install put things (install-into-target.sh, system-setup.sh, agent-net install) ---
LIB_DIR="/usr/local/lib/sandbox-vm"
# Written by agent-net install (system-setup.sh runs it), not copied from the seed
POPUP_AUTOSTART="/etc/xdg/autostart/sb-agent-net-popup.desktop"
VM_CONF="/etc/sb-vm.conf"
TOOLS_CONF="/etc/sb-dev-tools.conf"
NET_CONF="/etc/sb-agent-net.conf"
NET_DETECTED="/var/lib/sb-agent-net/detected.conf"
# How agent-net detect's last lookup of this network's public IPv4 address went: "found|failed DATE"
NET_LAST_LOOKUP="/var/lib/sb-agent-net/last-lookup"
NET_LAST_LOOKUP6="/var/lib/sb-agent-net/last-lookup6"
SSHD_DROP_IN="/etc/ssh/sshd_config.d/10-sandbox.conf"
BWRAP_PROFILE="/etc/apparmor.d/bwrap"
SHIPPED_BWRAP_PROFILE="/etc/apparmor.d/bwrap-userns-restrict"
APPARMOR_PROFILES="/sys/kernel/security/apparmor/profiles"
GUEST_AGENT_PORT="/dev/virtio-ports/org.qemu.guest_agent.0"
KVM_DEVICE="/dev/kvm"
# Where a crashing program's core dump goes: a file pattern, or "|PROGRAM ARGS" (man core)
CORE_PATTERN="/proc/sys/kernel/core_pattern"
# What the install puts in place: MANIFEST in install-into-target.sh (tests/test-install-lists.sh
# keeps these in step with it), plus the sshd drop-in it writes and system-setup.sh's bwrap profile
INSTALLED_PROGRAMS=(
    /usr/local/bin/agent-net /usr/local/bin/llm-proxy /usr/local/bin/sb-firstrun
    /usr/local/bin/verify-vm "$LIB_DIR/system-setup.sh" "$LIB_DIR/dev-tools-system.sh"
    "$LIB_DIR/dev-tools-user.sh" "$LIB_DIR/dev-tools-claude.sh" "$LIB_DIR/dev-tools-codex.sh"
    "$LIB_DIR/dev-tools-grok.sh" "$LIB_DIR/dev-tools-jetbrains.sh" "$LIB_DIR/dev-tools-android.sh"
    "$LIB_DIR/auto-resize.sh" "$LIB_DIR/screensave.sh" "$LIB_DIR/panel-launchers.sh"
)
INSTALLED_FILES=(
    "$LIB_DIR/netrule.py" "$LIB_DIR/llm-proxy.conf" "$LIB_DIR/llm-proxy-forward.conf"
    /etc/systemd/system/sb-llm-proxy.service "$LIB_DIR/tool-set-lib.sh"
    "$LIB_DIR/firstrun/sb-admin.sh" "$LIB_DIR/firstrun/sb-agent.sh"
    /etc/xdg/autostart/sb-firstrun.desktop /etc/xdg/autostart/sb-auto-resize.desktop
    /etc/xdg/autostart/sb-screensave.desktop /etc/xdg/autostart/sb-panel-launchers.desktop
    "$VM_CONF" "$TOOLS_CONF" "$NET_CONF" "$NET_DETECTED" "$SSHD_DROP_IN" "$BWRAP_PROFILE"
)
# Every private network, as `netrule.py private` lists them; setup.sh blocks all of them for sb-agent
PRIVATE_NETWORKS=(
    10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10 192.0.0.0/24 198.18.0.0/15
    fc00::/7 fe80::/10 fec0::/10 64:ff9b:1::/48 64:ff9b::a00:0/104 64:ff9b::ac10:0/108
    64:ff9b::c0a8:0/112 64:ff9b::a9fe:0/112 64:ff9b::6440:0/106 64:ff9b::c000:0/120
    64:ff9b::c612:0/111
)
# Groups that would give sb-agent root, or sb-admin's password: shadow reads its hash, input every
# keystroke at the desktop (the sudo password too), adm and systemd-journal the system logs. Ubuntu's
# polkit rule empower.rules allows every action to the empower group, which run0 --empower adds
# accounts to.
PRIVILEGED_GROUPS=(sudo admin wheel adm systemd-journal shadow input lxd incus-admin docker libvirt disk empower)
# The su programs system-setup.sh locks to root and the sudo group: util-linux's, then sudo-rs's
# (su-rs). tests/test-su-lock.sh keeps the two lists the same.
SU_PROGRAMS=(/usr/bin/su /usr/lib/cargo/bin/su)
# The line system-setup.sh adds to /etc/pam.d/su, for every other su, such as the core24 snap's.
# tests/test-su-lock.sh keeps it the same as system-setup.sh's.
SU_PAM_LINE='auth       requisite  pam_wheel.so use_uid group=sudo'

# Over SSH there's no DISPLAY. If this account is logged in at the VM's desktop, the display checks
# can use that session; if it can't be reached, they're skipped as usual.
use_desktop_session() {
    local session display
    [ -z "${DISPLAY:-}" ] || return 0
    session="$(loginctl show-user "$ME" --property=Display --value 2>/dev/null)" || return 0
    [ -n "$session" ] || return 0
    display="$(loginctl show-session "$session" --property=Display --value 2>/dev/null)" || return 0
    [ -n "$display" ] || return 0
    if DISPLAY="$display" XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}" timeout 5 xdpyinfo >/dev/null 2>&1; then
        export DISPLAY="$display" XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}"
    fi
}
use_desktop_session

# Only one account's desktop is on the VM's screen at a time. In the other, glxinfo waits forever.
desktop_on_screen() {
    local session
    session="$(loginctl show-user "$ME" --property=Display --value 2>/dev/null)" || return 0
    [ "$(loginctl show-session "$session" --property=Active --value 2>/dev/null)" != no ]
}

# --- Output ---
PASSED=0; FAILED=0; WARNED=0
if [ -t 1 ]; then
    GREEN=$'\e[32m'; RED=$'\e[31m'; YELLOW=$'\e[33m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
else
    GREEN=""; RED=""; YELLOW=""; BOLD=""; RESET=""
fi
pass() { printf '  %sPASS%s  %s\n' "$GREEN" "$RESET" "$1"; PASSED=$((PASSED + 1)); }
fail() { printf '  %sFAIL%s  %s\n' "$RED" "$RESET" "$1"; FAILED=$((FAILED + 1)); }
warn() { printf '  %sWARN%s  %s\n' "$YELLOW" "$RESET" "$1"; WARNED=$((WARNED + 1)); }
skip() { printf '  SKIP  %s\n' "$1"; }
# A detail under the line above it
detail() { printf '        %s\n' "$1"; }
section() { printf '\n%s%s%s\n' "$BOLD" "$1" "$RESET"; }

# check "description" command...: PASS if the command succeeds
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

# Runs a command the way a new terminal would, with ~/.bashrc loaded (nvm, SDKMAN, PATH, DOCKER_HOST)
in_shell() {
    bash -ic "$1" 2>/dev/null
}

# in_list WORD LIST: succeeds if WORD is one of the space-separated words in LIST
in_list() {
    [[ " $2 " == *" $1 "* ]]
}

# package_state PACKAGE: dpkg's state of PACKAGE (installed, half-configured, unpacked, ...), or
# nothing if dpkg doesn't know it
package_state() {
    dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null
}

# package_installed PACKAGE: succeeds if dpkg has PACKAGE installed (and configured)
package_installed() {
    [ "$(package_state "$1")" = "installed" ]
}

# package_on_disk PACKAGE: succeeds if PACKAGE's files are installed, also when its install failed
# part-way: its app can run then too. The same states as dev-tools-system.sh's package_on_disk,
# which restricts every such AI app to sb-agent.
package_on_disk() {
    case "$(package_state "$1")" in
        installed|unpacked|half-configured|half-installed|triggers-awaited|triggers-pending) return 0 ;;
    esac
    return 1
}

# unit_on UNIT: succeeds if systemd has UNIT enabled and active
unit_on() {
    [ "$(systemctl is-enabled "$1" 2>/dev/null)" = "enabled" ] \
        && [ "$(systemctl is-active "$1" 2>/dev/null)" = "active" ]
}

# gib KIB: KIB as GiB with one decimal, e.g. 15.6
gib() {
    awk -v kib="$1" 'BEGIN { printf "%.1f", kib / 1048576 }'
}

# sha256 FILE: FILE's checksum, as the dev-tools scripts and sb-firstrun record it
sha256() {
    sha256sum "$1" 2>/dev/null | cut -d' ' -f1
}

# --- Settings ---

# read_conf FILE KEY...: sets each KEY that FILE assigns (KEY=VALUE lines, as setup.sh writes them)
# without running FILE. One pair of quotes around VALUE is removed, as is a " # comment" after an
# unquoted one. Fails if FILE can't be read.
read_conf() {
    local file="$1" line key value wanted
    local assign_re='^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
    local double_re='^"([^"]*)"[[:space:]]*(#.*)?$' single_re="^'([^']*)'[[:space:]]*(#.*)?\$"
    shift
    [ -r "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ $assign_re ]] || continue
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]%$'\r'}"
        if [[ "$value" =~ $double_re ]] || [[ "$value" =~ $single_re ]]; then
            value="${BASH_REMATCH[1]}"
        else
            value="${value%%[[:space:]]#*}"
            value="${value%"${value##*[![:space:]]}"}"
        fi
        for wanted in "$@"; do
            if [ "$key" = "$wanted" ]; then
                printf -v "$key" '%s' "$value"
            fi
        done
    done < "$file"
}

# What setup.sh made this VM with (host/common/render-seed.py writes /etc/sb-vm.conf)
CPUS=""; MEMORY_MIB=""; DISK_GIB=""; GUEST_ARCH=""; HOST_PLATFORM=""
NETWORK_MODE=""; CLIPBOARD=""; SOUND=""; GPU_ACCEL=""; VM_NAME=""; UBUNTU_RELEASE=""
VM_CONF_READ=false
if read_conf "$VM_CONF" CPUS MEMORY_MIB DISK_GIB GUEST_ARCH HOST_PLATFORM \
    NETWORK_MODE CLIPBOARD SOUND GPU_ACCEL VM_NAME UBUNTU_RELEASE; then
    VM_CONF_READ=true
fi
WANT_MEM_MIB=""
if [[ "$MEMORY_MIB" =~ ^[0-9]+$ ]]; then
    WANT_MEM_MIB="$MEMORY_MIB"
fi
WANT_DISK_GIB="$DISK_GIB"
[[ "$WANT_DISK_GIB" =~ ^[0-9]+$ ]] || WANT_DISK_GIB=""
[[ "$CPUS" =~ ^[0-9]+$ ]] || CPUS=""

# The host decides what the VM can have: a Linux host (KVM) gives it 3D acceleration (virgl) and
# nested KVM. A Mac VM gets neither: UTM can't give it KVM, and setup.sh picks UTM's display card
# without GL (virtio-gpu-pci, in host/mac/template.plist).
PLATFORM_PROBLEM=""
case "$HOST_PLATFORM" in
    linux|mac) ;;
    *)
        PLATFORM_PROBLEM="HOST_PLATFORM='$HOST_PLATFORM' in $VM_CONF isn't linux or mac, so this assumes linux"
        HOST_PLATFORM="linux" ;;
esac

# Which optional tool sets setup.sh turned on (/etc/sb-dev-tools.conf)
CLAUDE=false; CODEX=false; GROK=false; JETBRAINS=false; ANDROID=false
# shellcheck disable=SC2034  # read by name, in check_app
VSCODE=false CURSOR=false
read_conf "$TOOLS_CONF" CLAUDE CODEX GROK VSCODE CURSOR JETBRAINS ANDROID

# How to describe the host in messages
host_name() {
    if [ "$HOST_PLATFORM" = "mac" ]; then echo "a Mac (UTM)"; else echo "a Linux host (KVM)"; fi
}

# --------------------------------------------------------------------------------------------------
check_install() {
    local path missing="" made="" not_programs=""
    section "Install"
    if [ "$VM_CONF_READ" != "true" ]; then
        warn "no $VM_CONF, so the VM's size and settings can't be compared with what setup.sh used, and this assumes a Linux (KVM) host"
    elif [ -n "$PLATFORM_PROBLEM" ]; then
        warn "$PLATFORM_PROBLEM"
    fi
    for path in "${INSTALLED_PROGRAMS[@]}"; do
        if [ ! -f "$path" ]; then
            missing="$missing $path"
        elif [ ! -x "$path" ]; then
            not_programs="$not_programs $path"
        fi
    done
    for path in "${INSTALLED_FILES[@]}"; do
        [ ! -f "$path" ] || continue
        case "$path" in
          # detect writes it again; check_detected warns until then
          "$NET_DETECTED") ;;
          # Made for this VM, from setup.sh's options, not copied from vm/
          "$VM_CONF"|"$TOOLS_CONF"|"$NET_CONF"|"$SSHD_DROP_IN"|"$BWRAP_PROFILE") made="$made $path" ;;
          *) missing="$missing $path" ;;
        esac
    done
    if [ -z "$missing$made$not_programs" ]; then
        if [ -f "$NET_DETECTED" ]; then
            pass "the install put the sandbox's $(( ${#INSTALLED_PROGRAMS[@]} + ${#INSTALLED_FILES[@]} )) files in place"
        else
            pass "the install put the sandbox's other $(( ${#INSTALLED_PROGRAMS[@]} + ${#INSTALLED_FILES[@]} - 1 )) files in place ($NET_DETECTED: see the firewall checks)"
        fi
    fi
    if [ -n "$missing" ]; then
        fail "missing from the install:$missing (copy them from the repo's vm/ folder with sudo install, as docs/how-it-works.md section 8 says, or recreate the VM)"
    fi
    if [ -n "$made" ]; then
        fail "missing from the install:$made (setup.sh's seed or the install made these for this VM: recreate the VM)"
    fi
    if [ -n "$not_programs" ]; then
        fail "not executable:$not_programs (as sb-admin: sudo chmod 755 FILE)"
    fi
    # The installer leaves cloud-init on for the first boot, where it would apply the installer's
    # leftover user config; it isn't needed, as the install itself sets everything up
    if [ -e "/etc/cloud/cloud-init.disabled" ]; then
        pass "cloud-init is off (/etc/cloud/cloud-init.disabled)"
    else
        fail "cloud-init isn't turned off, so it may change the accounts at a boot (as sb-admin: sudo touch /etc/cloud/cloud-init.disabled)"
    fi
    # The host asks the guest agent for the VM's address (setup.sh's next steps, sandbox-git)
    if ! package_installed qemu-guest-agent; then
        fail "qemu-guest-agent isn't installed, so the host can't find the VM's address (as sb-admin: sudo apt install qemu-guest-agent)"
    elif [ ! -e "$GUEST_AGENT_PORT" ]; then
        fail "the VM has no guest agent channel ($GUEST_AGENT_PORT), so the host can't find its address; recreate the VM with setup.sh"
    elif [ "$(systemctl is-active qemu-guest-agent 2>/dev/null)" = "active" ]; then
        pass "qemu-guest-agent is running (the host finds the VM's address through it)"
    else
        fail "qemu-guest-agent isn't running, so the host can't find the VM's address (see: systemctl status qemu-guest-agent)"
    fi
}

# --------------------------------------------------------------------------------------------------
# The password change that chage -d 0 forces at the first login
check_password() {
    local last_change
    if [ "$ME" = "root" ]; then
        return
    fi
    # chage -d 0 sets the last change to day 0; it moves on once the user sets a new password
    last_change="$(passwd -S "$ME" 2>/dev/null | awk '{print $3}')"
    if [ -z "$last_change" ]; then
        warn "couldn't read $ME's password status"
    elif [[ "$last_change" == 01/01/1970 || "$last_change" == 1970-01-01 ]]; then
        fail "$ME still has the temporary password"
    else
        pass "$ME has set their own password"
    fi
}

# check_su PATH...: each su program must be root:sudo 4750, so sb-agent can't start it. The first
# must be there (util-linux's su). The others are checked if they're installed.
check_su() {
    local path mode locked=true first=true
    for path in "$@"; do
        if [ "$first" = true ] || [ -e "$path" ]; then
            mode="$(stat -c '%U:%G %a' "$path" 2>/dev/null)" || mode=""
            if [ "$mode" != "root:sudo 4750" ]; then
                locked=false
                fail "$path is ${mode:-missing}, not root:sudo 4750, so sb-agent could su to sb-admin (as sb-admin: sudo dpkg-statoverride --update --force-statoverride-add --add root sudo 4750 $path)"
            fi
        fi
        first=false
    done
    if [ "$locked" = true ]; then
        pass "only root and the sudo group can run su or su-rs, so sb-agent can't use sb-admin's password with them"
    fi
}

# check_su_pam FILE: FILE (/etc/pam.d/su) must hold SU_PAM_LINE. Other copies of su, such as the
# core24 snap's, are setuid root for everyone and read that file, so the line is what refuses
# sb-agent there, before the password prompt. In sb-agent's run, each snap's su is also tried once:
# it must refuse without asking for a password.
check_su_pam() {
    local su out asked=""
    if grep -qxF "$SU_PAM_LINE" "$1" 2>/dev/null; then
        pass "$1 refuses su to anyone outside the sudo group, so the snaps' own su can't take sb-admin's password either"
    else
        fail "$1 has no '$SU_PAM_LINE' line, so another su, such as the core24 snap's, lets sb-agent try sb-admin's password (as sb-admin: add it after the pam_rootok line, as vm/system-setup.sh does)"
    fi
    [ "$ME" = sb-agent ] || return 0
    for su in /snap/*/current/usr/bin/su; do
        [ -u "$su" ] || continue
        if out="$(timeout 10 "$su" sb-admin -c true </dev/null 2>&1)"; then
            asked="$asked $su"
        else
            case "$out" in *assword*) asked="$asked $su" ;; esac
        fi
    done
    if [ -n "$asked" ]; then
        fail "these su programs let sb-agent try sb-admin's password:$asked (add the pam_wheel line to $1)"
    fi
}

# sb-admin has sudo; sb-agent has nothing that leads to root, and is in kvm for the Android emulators
check_groups() {
    local groups group bad="" members gid primary rule rule_text
    if in_list sudo "$(id -nG sb-admin 2>/dev/null)"; then
        pass "sb-admin can use sudo"
    else
        fail "sb-admin isn't in the sudo group"
    fi
    if ! groups="$(id -nG sb-agent 2>/dev/null)"; then
        return
    fi
    for group in "${PRIVILEGED_GROUPS[@]}"; do
        if in_list "$group" "$groups"; then
            bad="$bad $group"
        fi
    done
    if [ -z "$bad" ]; then
        pass "sb-agent has no sudo or admin groups (its groups: $groups)"
    else
        fail "sb-agent is in:$bad, which can lead to root or to sb-admin's password; remove it (as sb-admin: sudo gpasswd -d sb-agent GROUP)"
    fi
    if getent group kvm >/dev/null; then
        if in_list kvm "$groups"; then
            pass "sb-agent is in the kvm group (Android emulators)"
        else
            fail "sb-agent isn't in the kvm group (as sb-admin: sudo usermod -aG kvm sb-agent; then log sb-agent out and in)"
        fi
    fi
    # Membership in the sb-agent group opens sb-agent's home and the AI apps' folders, and so does
    # having it as an account's own (primary) group, which the group's member list doesn't show
    members="$(getent group sb-agent | cut -d: -f4)"
    gid="$(getent group sb-agent | cut -d: -f3)"
    if [ -n "$gid" ]; then
        primary="$(getent passwd | awk -F: -v gid="$gid" '$4 == gid && $1 != "sb-agent" { print $1 }' | paste -sd, -)"
        members="${members:+$members${primary:+,}}$primary"
    fi
    if [ -z "$members" ] || [ "$members" = "sb-agent" ]; then
        pass "no other account is in the sb-agent group (which opens the AI apps and sb-agent's home)"
    else
        fail "the sb-agent group has other accounts in it, or as their own group: $members; only sb-agent should be (as sb-admin, for each: sudo gpasswd -d NAME sb-agent, or for its own group: sudo usermod -g GROUP NAME)"
    fi
    # su and polkit would otherwise let sb-agent use sb-admin's password (system-setup.sh)
    check_su "${SU_PROGRAMS[@]}"
    check_su_pam /etc/pam.d/su
    # Only root and polkitd can open rules.d; sb-admin's sudo is used if it needs no password right
    # now (sudo -v first)
    rule="/etc/polkit-1/rules.d/10-sb-agent-no-admin.rules"
    if [ -x "${rule%/*}" ]; then
        rule_text="$(cat "$rule" 2>/dev/null)"
    elif [ "$ME" = "sb-admin" ] && sudo -n true 2>/dev/null; then
        rule_text="$(sudo -n cat "$rule" 2>/dev/null)"
    elif [ "$ME" = "sb-admin" ]; then
        skip "the polkit rule (needs root: run sudo -v, then this again)"
        return
    else
        skip "the polkit rule (needs root: checked as sb-admin, with sudo)"
        return
    fi
    # Keyed on the sudo group: a rule on the name sb-agent misses its rootless containers' UIDs
    local admin=false udisks=false
    if grep -qF '!subject.isInGroup("sudo")' <<< "$rule_text" && grep -qF '"unix-user:root"' <<< "$rule_text"; then
        admin=true
    fi
    if grep -qF '!subject.isInGroup("sudo")' <<< "$rule_text" && grep -qF '"org.freedesktop.udisks2."' <<< "$rule_text"; then
        udisks=true
    fi
    if [ "$admin" = true ] && [ "$udisks" = true ]; then
        pass "polkit never accepts an administrator's password from sb-agent or its containers, and refuses them udisks (mounting disk images)"
    elif [ -z "$rule_text" ]; then
        fail "/etc/polkit-1/rules.d/10-sb-agent-no-admin.rules is missing, so polkit prompts (pkexec, ...) would let sb-agent use sb-admin's password, and sb-agent's desktop session could mount or format disk images as root through udisks (system-setup.sh writes it at install; recreate the VM, or copy that rule from vm/system-setup.sh)"
    else
        [ "$admin" = true ] ||
            fail "/etc/polkit-1/rules.d/10-sb-agent-no-admin.rules isn't the rule system-setup.sh writes now, so polkit prompts (pkexec, ...) may let sb-agent's containers use sb-admin's password (recreate the VM, or copy that rule from vm/system-setup.sh)"
        [ "$udisks" = true ] ||
            fail "/etc/polkit-1/rules.d/10-sb-agent-no-admin.rules lacks the udisks rule system-setup.sh writes now, so sb-agent's desktop session can mount or format disk images as root (recreate the VM, or copy that rule from vm/system-setup.sh)"
    fi
}

check_homes() {
    local user home perms
    for user in sb-admin sb-agent; do
        home="/home/$user"
        perms="$(stat -c '%a %U' "$home" 2>/dev/null)"
        if [ "$perms" = "750 $user" ]; then
            pass "$home is private to $user (mode 750)"
        else
            fail "$home is '${perms:-missing}' (mode and owner); it should be 750 and $user's, so the other account can't read it (as sb-admin: sudo chmod 750 $home)"
        fi
    done
}

# sshd_settings FILE...: prints "keyword value" (lowercase) for the first value sshd reads for each
# keyword, from FILEs in the order given. Ignores Match blocks: check_ssh uses it only when it can't
# run sshd -T as root.
sshd_settings() {
    awk '
        FNR == 1 { in_match = 0 }
        { sub(/#.*/, ""); sub(/^[ \t]+/, "") }
        $0 == "" { next }
        {
            split($0, field, /[ \t]*=[ \t]*|[ \t]+/)
            key = tolower(field[1])
            if (key == "match") { in_match = 1; next }
            if (in_match || key in seen) next
            seen[key] = 1
            print key, tolower(field[2])
        }' "$@"
}

check_ssh() {
    local file files=() unreadable="" settings="" setting value bad="" forwards="" keys unchecked source
    if [ ! -f "$SSHD_DROP_IN" ]; then
        fail "no $SSHD_DROP_IN, so SSH may accept passwords"
    else
        # As root, sshd itself says what sb-agent gets when it logs in from the VM itself, with the
        # Match blocks for that login. A Match block for another account or address isn't checked.
        # Without root, the files are read here, and that can't follow Match blocks.
        if [ "$ME" != "sb-admin" ]; then
            unchecked="Match blocks weren't checked: that takes root (sb-admin's run, after sudo -v)"
        elif ! sudo -n true 2>/dev/null; then
            unchecked="Match blocks weren't checked: that takes root (run sudo -v, then this again)"
        elif settings="$(sudo -n sshd -T -C user=sb-agent,host=localhost,addr=127.0.0.1 2>/dev/null)"; then
            unchecked=""
        else
            settings=""
            unchecked="Match blocks weren't checked: sudo sshd -T failed"
        fi
        if [ -z "$unchecked" ]; then
            source="sshd -T for sb-agent from 127.0.0.1, with the Match blocks for that login"
        else
            source="$SSHD_DROP_IN; $unchecked"
        fi
        # sshd reads the drop-ins (in name order) first, from the Include at the top of sshd_config,
        # and keeps the first value it reads. So once the files read so far set all six, the
        # later ones can't change them, and whether those can be read (cloud-init makes its
        # 50-cloud-init.conf readable only by root) doesn't matter.
        for file in $(printf '%s\n' /etc/ssh/sshd_config.d/*.conf | LC_ALL=C sort) "/etc/ssh/sshd_config"; do
            [ -n "$unchecked" ] || break
            [ -f "$file" ] || continue
            if [ ! -r "$file" ]; then
                unreadable="$unreadable $file"
                continue
            fi
            files+=("$file")
            settings="$(sshd_settings "${files[@]}")"
            if [ "$(grep -cE '^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin|allowagentforwarding|x11forwarding|allowstreamlocalforwarding) ' <<< "$settings")" -eq 6 ]; then
                break
            fi
        done
        for setting in PasswordAuthentication KbdInteractiveAuthentication PermitRootLogin; do
            value="$(awk -v key="${setting,,}" '$1 == key { print $2 }' <<< "$settings")"
            [ "$value" = "no" ] || bad="$bad $setting=${value:-default}"
        done
        # Unset means yes for agent and Unix-socket forwarding (and Ubuntu's sshd_config turns on X11)
        for setting in AllowAgentForwarding X11Forwarding AllowStreamLocalForwarding; do
            value="$(awk -v key="${setting,,}" '$1 == key { print $2 }' <<< "$settings")"
            [ "$value" = "no" ] || forwards="$forwards $setting=${value:-default}"
        done
        if [ -n "$bad" ]; then
            fail "SSH isn't key-only:$bad (see $SSHD_DROP_IN and the other files in /etc/ssh/sshd_config.d)"
        elif [ -n "$unreadable" ]; then
            warn "SSH looks key-only, but these can't be read to be sure:$unreadable (as sb-admin: sudo sshd -T | grep -Ei 'passwordauth|kbdinteractive|permitroot')"
        else
            pass "SSH takes keys only: no passwords, no root logins ($source)"
        fi
        if [ -n "$forwards" ]; then
            fail "SSH lets a login forward the host's SSH agent, X display or Unix sockets into the VM, where any sb-agent process could use them:$forwards (see $SSHD_DROP_IN)"
        elif [ -n "$unreadable" ]; then
            warn "SSH looks like it forwards no agent, X11 or Unix sockets, but these can't be read to be sure:$unreadable (as sb-admin: sudo sshd -T | grep -Ei 'agentforwarding|x11forwarding|streamlocalforwarding')"
        else
            pass "SSH forwards no SSH agent, X11 or Unix sockets into the VM ($source)"
        fi
    fi
    if [ "$(systemctl is-active ssh.socket 2>/dev/null)" = "active" ] \
        || [ "$(systemctl is-active ssh.service 2>/dev/null)" = "active" ]; then
        pass "the SSH server is listening"
    else
        fail "the SSH server isn't listening (as sb-admin: sudo systemctl enable --now ssh.socket)"
    fi
    if [ "$ME" != "root" ]; then
        keys="$(grep -cE '^(ssh-|ecdsa-|sk-)' "$HOME/.ssh/authorized_keys" 2>/dev/null)"
        if [ "${keys:-0}" -gt 0 ]; then
            pass "the host's SSH keys are installed for $ME ($keys in ~/.ssh/authorized_keys)"
        else
            fail "no SSH keys in $ME's ~/.ssh/authorized_keys, so the host can't log in as $ME"
        fi
    fi
}

check_accounts() {
    local user
    section "Accounts and SSH"
    if [ "$ME" = "root" ]; then
        warn "running as root: run this as sb-admin or sb-agent, without sudo, to check their accounts"
    fi
    check_password
    for user in sb-admin sb-agent; do
        check "user $user exists" id "$user"
    done
    check_groups
    check_homes
    check_ssh
}

# --------------------------------------------------------------------------------------------------
# root_disk_kib: the size of the disk that holds /, in KiB (empty if it can't be found)
root_disk_kib() {
    local source disk bytes
    source="$(findmnt -no SOURCE / 2>/dev/null)" || return 0
    disk="$(lsblk -no PKNAME "$source" 2>/dev/null | head -1)"
    [ -n "$disk" ] || return 0
    bytes="$(lsblk -bdno SIZE "/dev/$disk" 2>/dev/null)"
    [[ "$bytes" =~ ^[0-9]+$ ]] && echo $((bytes / 1024))
}

check_hardware() {
    local have_cpus mem_kib disk_kib fs_kib free_kib sound_card=false
    section "Hardware"
    if [ -n "$GUEST_ARCH" ] && [ "$GUEST_ARCH" != "$ARCH" ]; then
        fail "the VM's CPU is $ARCH, but setup.sh made it for $GUEST_ARCH"
    else
        pass "$ARCH CPU, on $(host_name)"
    fi
    # getconf, not nproc: nproc follows OMP_NUM_THREADS and CPU affinity
    have_cpus="$(getconf _NPROCESSORS_ONLN)"
    if [ -z "$CPUS" ]; then
        warn "$have_cpus CPUs (no CPUS in $VM_CONF to compare with)"
    elif [ "$have_cpus" -ge "$CPUS" ]; then
        pass "$have_cpus CPUs"
    else
        fail "$have_cpus CPUs, expected $CPUS"
    fi
    mem_kib="$(awk '/^MemTotal:/ {print $2}' "/proc/meminfo" 2>/dev/null)"
    mem_kib="${mem_kib:-0}"
    # The kernel keeps some memory for itself, so allow ~15% less
    if [ -z "$WANT_MEM_MIB" ]; then
        warn "$(gib "$mem_kib") GiB memory (no MEMORY_MIB in $VM_CONF to compare with)"
    elif [ $((mem_kib / 1024)) -ge $((WANT_MEM_MIB * 85 / 100)) ]; then
        pass "$(gib "$mem_kib") GiB memory (configured: $(gib $((WANT_MEM_MIB * 1024))) GiB)"
    else
        fail "$(gib "$mem_kib") GiB memory, expected about $(gib $((WANT_MEM_MIB * 1024))) GiB"
    fi
    disk_kib="$(root_disk_kib)"
    fs_kib="$(df -k --output=size / | tail -1 | tr -d ' ')"
    free_kib="$(df -k --output=avail / | tail -1 | tr -d ' ')"
    if [ -z "$WANT_DISK_GIB" ]; then
        warn "$(gib "$fs_kib") GiB root filesystem, $(gib "$free_kib") GiB free (no DISK_GIB in $VM_CONF to compare with)"
    elif [ -n "$disk_kib" ] && [ "$disk_kib" -lt $((WANT_DISK_GIB * 1048576 * 99 / 100)) ]; then
        fail "$(gib "$disk_kib") GiB disk, expected $WANT_DISK_GIB GiB"
    elif [ "$fs_kib" -lt $((WANT_DISK_GIB * 1048576 * 85 / 100)) ]; then
        # The EFI partition and the filesystem's own records take a few percent
        fail "the root filesystem is only $(gib "$fs_kib") GiB of the $WANT_DISK_GIB GiB disk (it may not fill the disk)"
    else
        pass "$WANT_DISK_GIB GiB disk: $(gib "$fs_kib") GiB root filesystem, $(gib "$free_kib") GiB free"
    fi
    # Sound (setup.sh's --no-sound). With a sound card, the viewer gives the VM this host's
    # microphone whenever something in the VM records, while the VM's window is open.
    if grep -Eq '^ *[0-9]+ \[' /proc/asound/cards 2>/dev/null; then
        sound_card=true
    fi
    if [ "$sound_card" = true ] && [ "$SOUND" = false ]; then
        fail "the VM has a sound card, though it was created without one (--no-sound). On the host: virt-xml -c qemu:///system NAME --remove-device --sound all (Linux), or remove it in UTM's settings (Mac). Then shut the VM down and start it again: a reboot inside it keeps the old devices"
    elif [ "$sound_card" = true ]; then
        pass "sound is on, as set, so code in the VM can use the host's microphone (docs/network.md, \"Sound and the microphone\")"
    elif [ "$SOUND" = true ]; then
        warn "no sound card, though this VM was created with sound"
    else
        pass "no sound card, so the VM can't use the host's microphone"
    fi
    # 3D acceleration (--no-3d), which this can see with no desktop
    if [ "$GPU_ACCEL" = false ]; then
        if virgl_on; then
            fail "the VM's display card has 3D acceleration (virgl), though this VM was created without it (--no-3d). $(no_3d_fix)"
        else
            pass "no 3D acceleration, as this VM was created (--no-3d)"
        fi
    fi
    # QEMU's pointer also shows as a joystick any account can read (system-setup.sh's modprobe.d)
    if compgen -G '/dev/input/js*' >/dev/null; then
        fail "there's a joystick device ($(compgen -G '/dev/input/js*' | tr '\n' ' ' | sed 's/ $//')), through which any account can follow the pointer (as sb-admin: sudo modprobe -r joydev; /etc/modprobe.d/sb-no-joystick.conf keeps it from loading at boot)"
    else
        pass "no joystick device, so other accounts can't follow the pointer"
    fi
}

# virgl_on: succeeds if the VM's virtio display card (device 0x0010) has 3D acceleration: the first of
# its feature bits, VIRGL. Needs no desktop. VIRTIO_DEVICES: where sysfs lists the devices.
virgl_on() {
    local dev features
    for dev in "${VIRTIO_DEVICES:-/sys/bus/virtio/devices}"/*; do
        [ "$(cat "$dev/device" 2>/dev/null)" = 0x0010 ] || continue
        features="$(cat "$dev/features" 2>/dev/null)" || continue
        [ "${features:0:1}" != 1 ] || return 0
    done
    return 1
}

# How to turn 3D acceleration off again, for a VM created with --no-3d
no_3d_fix() {
    printf '%s' "On the host: virt-xml -c qemu:///system NAME --edit --video accel3d=no, then virt-xml -c qemu:///system NAME --edit --graphics gl.enable=no (Linux), or choose a display card without GL in UTM's settings (Mac). Then shut the VM down and start it again: a reboot inside it keeps the old devices"
}

# --------------------------------------------------------------------------------------------------
check_3d() {
    local renderer
    if ! desktop_on_screen; then
        skip "3D acceleration: $ME's desktop isn't the one on the VM's screen, so it can't be measured here"
        return
    fi
    renderer="$(timeout 15 glxinfo -B 2>/dev/null | awk -F': ' '/OpenGL renderer string/ {print $2}')"
    # --no-3d keeps the host's graphics stack out of the VM's reach, as --no-sound does its microphone
    if [[ "$renderer" == *virgl* ]] && [ "$GPU_ACCEL" = false ]; then
        fail "3D acceleration is on ($renderer), though this VM was created without it (--no-3d). $(no_3d_fix)"
    elif [[ "$renderer" == *virgl* ]]; then
        pass "3D acceleration: $renderer"
    elif [ -z "$renderer" ]; then
        fail "glxinfo gave no OpenGL renderer within 15 seconds (is mesa-utils installed?)"
    elif [ "$HOST_PLATFORM" = "mac" ]; then
        skip "3D acceleration: a Mac VM has none (setup.sh gives it UTM's virtio-gpu-pci display card, without GL), so it renders in software: $renderer"
    elif [ "$GPU_ACCEL" = false ]; then
        skip "3D acceleration: turned off when this VM was created (--no-3d), so it renders in software: $renderer"
    else
        warn "no 3D acceleration, software rendering: $renderer (setup.sh turns on virgl only when the host has an Intel or AMD GPU)"
    fi
}

check_display() {
    section "Display"
    # The login screen's X server, which root runs, so this needs no desktop session: when only the
    # login screen is up is when it matters
    check "LightDM starts the X server with -s 0 -dpms, so the login screen doesn't blank (system-setup.sh's lightdm.conf.d)" \
        sh -c 'pgrep -u root -a -x Xorg | grep -E -- " -s 0( |\$)" | grep -qE -- " -dpms( |\$)"'
    if [ -z "${DISPLAY:-}" ]; then
        skip "display checks (this run has no desktop session)"
        return
    fi
    check_3d
    # The viewer (virt-manager, UTM) only resizes the VM's display while spice-vdagent runs
    check "spice-vdagent is running (passes the window size to the VM)" pgrep -x spice-vdagent
    check "auto-resize is running for $ME" pgrep -u "$ME" -f sandbox-vm/auto-resize.sh
    check "the VM can't sleep (nothing could wake it: system-setup.sh's sleep.conf.d)" \
        sh -c 'busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanSuspend | grep -qE "\"(no|na)\""'
}

# --------------------------------------------------------------------------------------------------
check_kvm() {
    local flags
    section "Nested virtualization (KVM)"
    if [ "$HOST_PLATFORM" = "mac" ] && [ ! -e "$KVM_DEVICE" ]; then
        skip "KVM: UTM can't give a VM nested virtualization, so there's no $KVM_DEVICE here (Android emulators can't run in this VM)"
        return
    fi
    if [ "$ARCH" = "x86_64" ]; then
        flags="$(grep -cE '^flags.*\b(vmx|svm)\b' "/proc/cpuinfo" 2>/dev/null)"
        if [ "${flags:-0}" -gt 0 ]; then
            pass "CPU exposes VT-x/AMD-V ($flags vCPUs)"
        else
            fail "CPU has no vmx/svm flag: the VM needs --cpu host-passthrough and nested=Y on the host"
        fi
    fi
    if [ ! -e "$KVM_DEVICE" ]; then
        fail "$KVM_DEVICE doesn't exist (nested virtualization is off on the host, or the kvm module isn't loaded)"
    elif [ -r "$KVM_DEVICE" ] && [ -w "$KVM_DEVICE" ]; then
        pass "$ME can open $KVM_DEVICE"
    elif [ "$ME" = "sb-agent" ]; then
        fail "$ME can't open $KVM_DEVICE (needs the kvm group; log out and in after adding it)"
    else
        skip "$ME can't open $KVM_DEVICE (only sb-agent needs it, for the Android emulators)"
    fi
}

# HTTPS_SITES: the sites check_https tries, in order
HTTPS_SITES=(https://ubuntu.com https://github.com)

# check_https: HTTPS to the internet works if one of HTTPS_SITES answers. One site can time out now
# and then with nothing wrong in the VM (ubuntu.com did, about 1 try in 12, from a test VM), so a
# fail means none answered, and it shows curl's error for each.
check_https() {
    local url out errors=""
    for url in "${HTTPS_SITES[@]}"; do
        if out="$(curl -fsS -o /dev/null --max-time 15 "$url" 2>&1)"; then
            pass "HTTPS to the internet works ($url answered)"
            return 0
        fi
        out="$(printf '%s' "$out" | tr '\n' ' ')"
        errors="$errors; $url: ${out:-no answer}"
    done
    fail "HTTPS to the internet works: no site answered${errors}"
}

# --------------------------------------------------------------------------------------------------
check_network() {
    local tool missing=""
    section "Network"
    case "$NETWORK_MODE" in
        nat|bridged|"") ;;
        *) warn "NETWORK_MODE='$NETWORK_MODE' in $VM_CONF isn't nat or bridged" ;;
    esac
    check "DNS resolves ubuntu.com" getent hosts ubuntu.com
    check_https
    for tool in netstat ss nc telnet dig nslookup traceroute mtr whois tcpdump nmap curl wget git jq; do
        command -v "$tool" >/dev/null || missing="$missing $tool"
    done
    if [ -z "$missing" ]; then
        pass "network and build tools installed"
    else
        fail "missing tools:$missing (as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
    fi
}

# --------------------------------------------------------------------------------------------------
# rules FILE: FILE's rules, the way agent-net reads them: lines end at \n, \r\n or \r (a file
# edited on Windows still works), a comment may end a line, fields are split on any whitespace
rules() {
    { tr '\r' '\n' < "$1"; } 2>/dev/null | awk '{ sub(/#.*/, "") } NF'
}

# describe_rules RULES: one line for each rule in RULES (from rules) other than the private networks,
# such as "also blocked: 192.0.2.0/24 (host LAN (detected at setup))"
describe_rules() {
    awk -v private="${PRIVATE_NETWORKS[*]}" '
        BEGIN { split(private, list, " "); for (i in list) is_private[list[i]] = 1 }
        # label FROM: the words from field FROM on, in brackets
        function label(from,    text, i) {
            for (i = from; i <= NF; i++) text = text (i > from ? " " : "") $i
            return text == "" ? "" : " (" text ")"
        }
        $1 == "block-network" && !($2 in is_private) { print "also blocked: " $2 label(3) }
        $1 == "block" { print "blocked port: " $2 " " $3 "/" $4 label(5) }
        $1 == "allow-network" { print "allowed: " $2 label(3) }
        $1 == "allow" { print "allowed port: " $2 " " $3 "/" $4 label(5) }' <<< "$1"
}

# check_detected DETECTED [OPENED]: this network's public IPv4 address is blocked only if agent-net
# detect's last lookup found it, lately: detected.conf keeps the last few networks' addresses, so
# after the host moves, an old one there says nothing about the new network. DETECTED: the detected
# networks, one per line; OPENED: those an allow opens (check_private_blocked warns about each). The
# timer looks it up hourly, but the last lookup's record has only the date, so up to 2 days old
# passes.
check_detected() {
    local detected="$1" opened="${2:-}" result="" looked="" age=""
    { read -r result looked _ < "$NET_LAST_LOOKUP"; } 2>/dev/null || true
    if [[ "$looked" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        age=$(( ( $(date +%s) - $(date -d "$looked" +%s 2>/dev/null || date +%s) ) / 86400 ))
    fi
    if [ ! -f "$NET_DETECTED" ]; then
        warn "no $NET_DETECTED yet, so this network's public IPv4 address isn't blocked (as sb-admin: sudo agent-net detect)"
    elif ! grep -qE '^[^:]+$' <<< "$detected"; then
        warn "this network's public IPv4 address isn't detected yet, so it isn't blocked (agent-net detect runs at boot and hourly; as sb-admin: sudo agent-net detect)"
    elif [ -z "$result" ] || [ -z "$age" ]; then
        warn "agent-net detect hasn't looked up this network's public IPv4 address in this VM yet, so it may not be blocked: $(paste -sd' ' <<< "$detected") came from setup (as sb-admin: sudo agent-net detect)"
    elif [ "$result" != found ]; then
        warn "agent-net detect's last lookup, on $looked, failed, so this network's public IPv4 address may not be blocked: the ones in $NET_DETECTED were found before (as sb-admin: sudo agent-net detect)"
    elif [ "$age" -gt 2 ]; then
        warn "agent-net detect last looked up this network's public IPv4 address on $looked, $age days ago. If this host has moved since, the new network's address isn't blocked (as sb-admin: sudo agent-net detect)"
    elif [ -n "$opened" ]; then
        warn "agent-net detect found this network's public IPv4 address on $looked, but an allow opens part of what it blocks: $(paste -sd' ' <<< "$opened") (see the warning above)"
    else
        pass "agent-net detect found this network's public IPv4 address on $looked, and blocks: $(paste -sd' ' <<< "$detected") ($NET_DETECTED)"
    fi
    # IPv6: only a failure with an IPv6 route matters (none means the VM has no IPv6)
    result=""; looked=""
    { read -r result looked _ < "$NET_LAST_LOOKUP6"; } 2>/dev/null || true
    if [ "$result" = failed ]; then
        warn "agent-net detect's last IPv6 lookup, on $looked, failed though this VM has IPv6, so this network's IPv6 /48 may not be blocked (as sb-admin: sudo agent-net detect)"
    fi
}

# wholly_allowed NETWORKS ALLOWED...: prints "NETWORK ALLOWED" for each blocked network (NETWORKS, one
# per line) and each allowed network that covers it whole, so that blocking it does nothing. ALLOWED
# is printed as given, as the rules file has it (a single address without /32). An IPv4 network
# counts in its NAT64 form (64:ff9b::/96) too, as agent-net blocks that as well (nat64_form), unless
# that form is one of NETWORKS. Fails if python3 does.
wholly_allowed() {
    python3 -I -c '
import ipaddress, sys
NAT64 = ipaddress.ip_network("64:ff9b::/96")
allowed = []
for a in sys.argv[2:]:
    try:
        allowed.append((ipaddress.ip_network(a, strict=False), a))
    except ValueError:
        pass
listed = set()
for n in sys.argv[1].split():
    try:
        listed.add(ipaddress.ip_network(n, strict=False))
    except ValueError:
        pass
for n in sys.argv[1].split():
    try:
        net = ipaddress.ip_network(n, strict=False)
    except ValueError:
        continue
    forms = [net]
    # Its NAT64 form counts, unless that is a network of NETWORKS, named for itself
    if net.version == 4:
        nat64 = ipaddress.ip_network((int(NAT64.network_address) | int(net.network_address), 96 + net.prefixlen))
        if nat64 not in listed:
            forms.append(nat64)
    for a, given in allowed:
        if any(f.version == a.version and f.subnet_of(a) for f in forms):
            print(n, given)
' "$@" 2>/dev/null
}

# probe_address NETWORK ALLOWED...: prints an address in the IPv4 NETWORK that no ALLOWED network
# covers (its first one, usually its router), or nothing if its first 256 are all allowed. Fails if
# NETWORK isn't a network.
probe_address() {
    python3 -I -c '
import ipaddress, itertools, sys
try:
    net = ipaddress.ip_network(sys.argv[1], strict=False)
except ValueError:
    sys.exit(2)
allowed = []
for a in sys.argv[2:]:
    try:
        allowed.append(ipaddress.ip_network(a, strict=False))
    except ValueError:
        pass
for host in list(itertools.islice(net.hosts(), 256)) or [net.network_address]:
    if not any(host in a for a in allowed):
        print(host)
        break
' "$@" 2>/dev/null
}

# no_ipv6_route: says once that this VM has no IPv6 route, so nothing can leave that way and those
# rules can't be tested
IPV6_UNROUTED=false
no_ipv6_route() {
    if [ "$IPV6_UNROUTED" != true ]; then
        skip "the IPv6 probes: this VM has no IPv6 route to them, so nothing left it and those rules weren't tested"
    fi
    IPV6_UNROUTED=true
}

# probe_blocked NETWORK ALLOWED...: as sb-agent, connects to an address in the blocked NETWORK on the
# discard port: the firewall refuses that within about a second, with "No route to host" over IPv4
# and "Permission denied" over IPv6. Anything else means the packet went out, unless the VM has no
# IPv6 route at all, when it never left.
probe_blocked() {
    local net="$1" host error result start_ns elapsed_ms refused="No route to host"
    shift
    case "$net" in *:*) refused="Permission denied" ;; esac
    if ! host="$(probe_address "$net" "$@")"; then
        fail "couldn't read blocked network '$net' in $NET_CONF or $NET_DETECTED (as sb-admin: sudo agent-net status)"
        return
    fi
    if [ -z "$host" ]; then
        skip "connecting into $net: its first addresses are allowed exceptions"
        return
    fi
    start_ns="$(date +%s%N)"
    # shellcheck disable=SC2016  # $1 is expanded by the inner bash
    error="$(timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/9"' _ "$host" 2>&1)"
    result=$?
    elapsed_ms=$(( ($(date +%s%N) - start_ns) / 1000000 ))
    if [ "$result" -ne 0 ] && [[ "$error" == *"$refused"* ]] && [ "$elapsed_ms" -lt 2000 ]; then
        pass "the firewall refused sb-agent's connection into $net (to $host port 9, in ${elapsed_ms} ms)"
    elif [[ "$net" == *:* && "$error" == *"Network is unreachable"* ]]; then
        no_ipv6_route
    elif [ "$result" -eq 0 ]; then
        fail "sb-agent connected to $host port 9 in blocked network $net"
    else
        [ -n "$error" ] || error="no answer"
        fail "sb-agent's connection to $host in blocked network $net wasn't refused by the firewall (${error##*: } after ${elapsed_ms} ms)"
    fi
}

# probe_udp ADDRESS WHAT: as sb-agent, sends a UDP packet to ADDRESS on the discard port. UDP has no
# connection to refuse, but the send itself fails when the firewall stops the packet, so a send that
# succeeds means it went out. An error this doesn't expect is a warning, not a failure.
probe_udp() {
    local host="$1" what="$2" error result
    # shellcheck disable=SC2016  # $1 is expanded by the inner bash
    error="$(timeout 5 bash -c 'printf x >"/dev/udp/$1/9"' _ "$host" 2>&1)"
    result=$?
    if [ "$result" -eq 0 ]; then
        fail "sb-agent sent a UDP packet to $host ($what)"
    elif [[ "$host" == *:* && "$error" == *"Network is unreachable"* ]]; then
        no_ipv6_route
    elif [[ "$error" == *"Operation not permitted"* || "$error" == *"No route to host"* \
        || "$error" == *"Permission denied"* ]]; then
        pass "sb-agent can't send UDP to $host ($what)"
    else
        warn "couldn't tell if the firewall stopped UDP to $host ($what): ${error##*: }"
    fi
}

# pick_probe FAMILY NETS ALLOWED...: "NETWORK ADDRESS" for the first block in NETS (one per line) of
# FAMILY (4, or 6 without fe80::) with an address no ALLOWED network opens. A line that isn't a
# network (probe_address exits 2; the rules leave it out) is skipped. Prints nothing if no block has
# one; fails if python3 does.
pick_probe() {
    local family="$1" nets="$2" net host rc list
    shift 2
    if [ "$family" = 4 ]; then
        list="$(grep -v : <<< "$nets")"
    else
        list="$(grep : <<< "$nets" | grep -v '^fe80:')"
    fi
    while IFS= read -r net; do
        [ -n "$net" ] || continue
        host="$(probe_address "$net" "$@")"; rc=$?
        [ "$rc" -ne 2 ] || continue
        [ "$rc" -eq 0 ] || return 1
        if [ -n "$host" ]; then
            printf '%s %s\n' "$net" "$host"
            return 0
        fi
    done <<< "$list"
    return 0
}

# probe_udp_paths NETWORKS ALLOWED...: UDP into one blocked IPv4 and one blocked IPv6 network (the
# rules don't depend on the network, so one of each shows they cover UDP), then multicast. NETWORKS
# has one per line. fe80:: is left out: those addresses need an interface named, so a send fails
# before it reaches the rules.
probe_udp_paths() {
    local nets="$1" family picked host left
    shift
    for family in 4 6; do
        if ! picked="$(pick_probe "$family" "$nets" "$@")"; then
            fail "couldn't pick a blocked IPv$family address for the UDP probe (python3 failed)"
        elif [ -n "$picked" ]; then
            probe_udp "${picked#* }" "in blocked network ${picked%% *}"
        elif has_family "$family" "$nets"; then
            skip "UDP into a blocked IPv$family network: in each one, the first addresses are allowed exceptions"
        fi
    done
    # An allow rule can let multicast through (224.0.0.251:5353/udp), so these go through it too
    for host in 224.0.0.1 ff05::1; do
        if ! left="$(probe_address "$host" "$@")"; then
            fail "couldn't check whether an allow covers multicast $host (python3 failed)"
            continue
        fi
        [ -z "$left" ] || probe_udp "$host" "multicast"
    done
}

# has_family FAMILY NETS: whether NETS (one per line) has a network of FAMILY (4, or 6 without
# fe80::), as pick_probe reads them
has_family() {
    local six
    if [ "$1" = 4 ]; then
        grep -qE '^[^:]+$' <<< "$2"
    else
        six="$(grep : <<< "$2" | grep -v '^fe80:')" || true
        [ -n "$six" ]
    fi
}

# probe_rootless NETS ALLOWED...: probe_subordinate_uid on the first blocked IPv4 network (NETS, one
# per line) with an address no ALLOWED network opens, or a line that says why there's none
probe_rootless() {
    local nets="$1" picked
    shift
    if ! picked="$(pick_probe 4 "$nets" "$@")"; then
        fail "couldn't pick a blocked address for the rootless-container proof (python3 failed)"
    elif [ -n "$picked" ]; then
        probe_subordinate_uid "${picked%% *}" "$@"
    elif has_family 4 "$nets"; then
        skip "rootless containers: in each blocked IPv4 network, the first addresses are allowed exceptions"
    else
        skip "rootless containers: no blocked IPv4 network to try"
    fi
}

# subordinate_connect HOST [AS...]: connects to HOST's port 9 from sb-agent's first subordinate UID,
# as a rootless container's processes run (agent-net's agent_uids has to match it too). podman unshare
# gives that UID with no image to download: UID 1 in it. AS runs it, e.g. sudo -n -u sb-agent.
# Prints the connection's error, then "rc=N ms=N" for the connection alone, without podman's start.
# No such line means podman didn't get that far. Exits with 124 if it got no answer in 20 seconds.
# In sb-admin's run, podman runs as sb-agent, which could set it up to run code of its own. So it
# gets no terminal: no input, and setsid leaves it without a controlling terminal, so it can't open
# /dev/tty either. And it reads only the system's containers.conf, not sb-agent's.
subordinate_connect() {
    local host="$1"
    shift
    # shellcheck disable=SC2016  # $1, $s, $e and $r are the inner bash's
    "$@" setsid -w env CONTAINERS_CONF=/usr/share/containers/containers.conf \
        timeout 20 podman unshare setpriv --reuid=1 --regid=1 --clear-groups bash -c \
        's=$(date +%s%N); e="$( (exec 3<>"/dev/tcp/$1/9") 2>&1 )"; r=$?; '\
'printf "%s\nrc=%s ms=%s\n" "$e" "$r" "$(( ($(date +%s%N) - s) / 1000000 ))"' _ "$host" \
        </dev/null 2>&1
}

# probe_subordinate_uid NETWORK ALLOWED...: as sb-agent, a rootless container's UID must be refused
# going into a blocked network, at once, as the firewall refuses. A slow "No route to host" can be a
# missing host instead, so that's only a warning; sb-admin's run proves it with the firewall's counter.
# If podman can't run, that's not the firewall's fault, so it's a skip.
probe_subordinate_uid() {
    local net="$1" host out result status rc ms
    shift
    if ! command -v podman >/dev/null 2>&1 || ! command -v setpriv >/dev/null 2>&1; then
        skip "rootless containers: podman or setpriv isn't installed"
        return
    fi
    host="$(probe_address "$net" "$@")" || host=""
    if [ -z "$host" ]; then
        skip "rootless containers: no address in $net to try"
        return
    fi
    out="$(subordinate_connect "$host")"
    result=$?
    status="$(grep -E '^rc=[0-9]+ ms=[0-9]+$' <<< "$out" | tail -n 1)"
    rc="${status#rc=}"; rc="${rc%% *}"; ms="${status##*ms=}"
    if [ "$result" -eq 124 ]; then
        fail "a rootless container's UID wasn't stopped by the firewall going to $host in blocked network $net (no answer in 20 seconds)"
    elif [ -z "$status" ]; then
        out="$(tail -n 1 <<< "$out")"
        skip "rootless containers: couldn't run the check (${out##*: })"
    elif [ "$rc" -eq 0 ]; then
        fail "a rootless container's UID connected to $host port 9 in blocked network $net"
    elif [[ "$out" == *"No route to host"* ]] && [ "$ms" -lt 2000 ]; then
        pass "a rootless container's UID can't reach $net (refused in $ms ms)"
    elif [[ "$out" == *"No route to host"* ]]; then
        warn "couldn't tell if the firewall stopped a rootless container's UID going to $host: the refusal took $ms ms, and a missing host answers the same way (sb-admin's run, after sudo -v, checks the firewall's counter)"
    elif [[ "$out" == *"Connection refused"* ]]; then
        fail "a rootless container's UID wasn't stopped by the firewall going to $host in blocked network $net (a host there answered)"
    else
        out="$(grep -v '^rc=' <<< "$out" | tail -n 1)"
        warn "couldn't tell if the firewall stopped a rootless container's UID going to $host (${out##*: })"
    fi
}

# prove_subordinate_refused NETWORK HOST: as sb-admin, with sudo, a connection from a rootless
# container's UID must raise the firewall's counter too, as sb-agent's own does (check_rules_loaded).
# The connection itself must be refused first: the counter counts every refused packet, so it can
# rise without this one.
prove_subordinate_refused() {
    local net="$1" host="$2" before after out result status
    if ! sudo -n -u sb-agent sh -c 'command -v podman && command -v setpriv' </dev/null >/dev/null 2>&1; then
        skip "proving the firewall refuses a rootless container's UID: podman or setpriv isn't installed"
        return
    fi
    before="$(sudo -n agent-net loaded 2>/dev/null)" || before=""
    # From /: podman stops at once if it can't enter the folder it starts in, and sb-agent can't
    # enter sb-admin's home
    out="$(cd / && subordinate_connect "$host" sudo -n -u sb-agent)"
    result=$?
    after="$(sudo -n agent-net loaded 2>/dev/null)" || after=""
    status="$(grep -E '^rc=[0-9]+ ms=[0-9]+$' <<< "$out" | tail -n 1)"
    if [ "$result" -ne 124 ] && [ -z "$status" ]; then
        out="$(tail -n 1 <<< "$out")"
        skip "proving the firewall refuses a rootless container's UID: podman couldn't run as sb-agent (${out##*: })"
    elif [ -z "$before" ] || [ -z "$after" ]; then
        fail "the firewall's counter couldn't be read around a rootless container's connection (as sb-admin: sudo agent-net status)"
    elif [ "$result" -eq 124 ]; then
        fail "the firewall didn't refuse a rootless container's UID going to $host in $net: no answer in 20 seconds (as sb-admin: sudo agent-net apply)"
    elif [ "${status%% *}" = "rc=0" ]; then
        fail "a rootless container's UID connected to $host port 9 in blocked network $net (as sb-admin: sudo agent-net apply)"
    elif [[ "$out" != *"No route to host"* ]]; then
        out="$(grep -v '^rc=' <<< "$out" | tail -n 1)"
        fail "the firewall didn't refuse a rootless container's UID going to $host in $net (${out##*: }) (as sb-admin: sudo agent-net apply)"
    elif [ "$after" -gt "$before" ]; then
        pass "the firewall itself refused a rootless container's UID going to $host in $net (its counter rose from $before to $after)"
    else
        fail "the firewall didn't refuse a rootless container's UID going to $host in $net: its counter stayed at $before (as sb-admin: sudo agent-net apply)"
    fi
}

# The polkit rule from agent-net install: sb-agent can't change the network settings (e.g. add a VPN
# around its firewall)
check_network_settings_locked() {
    local permissions allowed
    if ! command -v nmcli >/dev/null; then
        skip "network settings lock (nmcli isn't installed)"
        return
    fi
    permissions="$(nmcli -t -f PERMISSION,VALUE general permissions 2>/dev/null)"
    allowed="$(awk -F: '$2 != "no" { sub(/^org\.freedesktop\.NetworkManager\./, "", $1); printf " %s", $1 }' <<< "$permissions")"
    if [ -z "$permissions" ]; then
        warn "couldn't ask NetworkManager what sb-agent may change (nmcli general permissions)"
    elif [ -z "$allowed" ]; then
        pass "sb-agent can't change the network settings (so it can't set up a VPN around the firewall)"
    else
        fail "sb-agent may change network settings:$allowed (as sb-admin: sudo agent-net install)"
    fi
}

# check_rules_loaded NETWORKS ALLOWED...: looks at what's really loaded, which takes root, and proves
# the firewall itself refuses sb-agent, and a rootless container's UID. A refused connection alone
# doesn't show that, as a router with no route to an address answers the same way: this connection
# must raise the firewall's own counter. sudo -u needs only sb-admin's sudo, not sb-agent's
# password. What runs as sb-agent reads from /dev/null, so nothing typed in sb-admin's terminal
# reaches it (podman: subordinate_connect).
check_rules_loaded() {
    local nets="$1" net host before after out result picked
    shift
    if [ "$ME" != "sb-admin" ]; then
        skip "that the firewall itself does the refusing: only root can look, and a router can refuse these probes too (checked as sb-admin, with sudo)"
        return
    fi
    if ! sudo -n true 2>/dev/null; then
        skip "whether the firewall's rules are in force (needs root: run sudo -v, then this again)"
        return
    fi
    if ! before="$(sudo -n agent-net loaded 2>/dev/null)"; then
        fail "sb-agent's firewall rules aren't in force, so sb-agent may reach every network (as sb-admin: sudo agent-net apply)"
        return
    fi
    pass "the firewall's rules are in force, ahead of any other outgoing rule"
    if ! picked="$(pick_probe 4 "$nets" "$@")"; then
        fail "couldn't pick a blocked address to prove the firewall refuses sb-agent (python3 failed)"
        return
    fi
    if [ -z "$picked" ]; then
        skip "proving the firewall refuses sb-agent: no blocked IPv4 address to try"
        return
    fi
    net="${picked%% *}" host="${picked#* }"
    if [ "$(sudo -n -u sb-agent id -un </dev/null 2>/dev/null)" != "sb-agent" ]; then
        skip "proving the firewall refuses sb-agent: sudo can't run a command as sb-agent"
        return
    fi
    # The connection itself must be refused first, as in prove_subordinate_refused
    # shellcheck disable=SC2016  # $1 is expanded by the inner bash
    out="$(sudo -n -u sb-agent timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/9"' _ "$host" </dev/null 2>&1)"
    result=$?
    after="$(sudo -n agent-net loaded 2>/dev/null)" || after=""
    if [ "$result" -eq 0 ]; then
        fail "sb-agent connected to $host port 9 in blocked network $net (as sb-admin: sudo agent-net apply)"
    elif [ "$result" -eq 124 ]; then
        fail "the firewall didn't refuse sb-agent's connection to $host in $net: no answer in 5 seconds (as sb-admin: sudo agent-net apply)"
    elif [[ "$out" != *"No route to host"* ]]; then
        out="$(tail -n 1 <<< "$out")"
        fail "the firewall didn't refuse sb-agent's connection to $host in $net (${out##*: }) (as sb-admin: sudo agent-net apply)"
    elif [ -z "$after" ]; then
        fail "the firewall's counter couldn't be read after sb-agent's connection (as sb-admin: sudo agent-net status)"
    elif [ "$after" -gt "$before" ]; then
        pass "the firewall itself refused sb-agent's connection to $host in $net (its counter rose from $before to $after)"
    else
        fail "the firewall didn't refuse sb-agent's connection to $host in $net: its counter stayed at $before (as sb-admin: sudo agent-net status)"
    fi
    prove_subordinate_refused "$net" "$host"
}

# The services agent-net turns off (agent-net deputies, which names them) run as their own users,
# so sb-agent's rules don't see what they do for it. Takes no root, so either account can look.
check_deputies() {
    local on
    if on="$(agent-net deputies 2>/dev/null)"; then
        pass "the system services that would reach your LAN for sb-agent are off (agent-net deputies)"
    elif [ -n "$on" ]; then
        fail "system services that would reach your LAN for sb-agent aren't off ($(paste -sd' ' <<< "$on")), so sb-agent can use them past its rules (as sb-admin: sudo agent-net install, which also turns on sb-agent-net-detect.timer)"
    else
        fail "couldn't tell whether the system services that would reach your LAN for sb-agent are off (as sb-admin: sudo agent-net status)"
    fi
}

# rxrpc and smc send through sockets of their own, which sb-agent's rules can't match, so agent-net
# stops their modules loading (BLOCKED_MODULES). Opening a socket loads one, so each must fail to open,
# as EAFNOSUPPORT. rxrpc needs AF_INET as its protocol, or it fails for that reason instead.
check_kernel_sockets() {
    local out open unsure names
    local KERNEL_SOCKETS_PY='
import errno, socket
for name, family, kind, proto in (("rxrpc", 33, socket.SOCK_DGRAM, socket.AF_INET),
                                  ("smc", 43, socket.SOCK_STREAM, 0)):
    try:
        socket.socket(family, kind, proto).close()
        print(name, "open")
    except OSError as e:
        print(name, "blocked" if e.errno == errno.EAFNOSUPPORT else "error: " + str(e))
'
    if ! out="$(python3 -I -c "$KERNEL_SOCKETS_PY" 2>&1)"; then
        warn "couldn't tell whether the rxrpc and smc kernel protocols are blocked: $out"
        return
    fi
    open="$(awk '$2 == "open" { print $1 }' <<< "$out" | paste -sd' ' -)"
    unsure="$(awk '$2 != "open" && $2 != "blocked"' <<< "$out" | paste -sd';' -)"
    names="$(awk '{ print $1 }' <<< "$out" | paste -sd' ' -)"
    if [ -n "$open" ]; then
        fail "the kernel protocols $open can be opened, and would send past sb-agent's rules (as sb-admin: sudo agent-net apply, then restart the VM)"
    elif [ -n "$unsure" ]; then
        warn "couldn't tell whether these kernel protocols are blocked: $unsure"
    else
        pass "the kernel protocols $names can't be opened, so they can't send past sb-agent's rules"
    fi
}

# via_nat64 BLOCKED ALLOWED: " in its NAT64 form" when an IPv6 ALLOWED opens an IPv4 BLOCKED (as
# wholly_allowed finds), else nothing
via_nat64() {
    [[ "$1" == *:* || "$2" != *:* ]] || echo " in its NAT64 form"
}

# check_private_blocked NETS DETECTED PORT_ALLOWS ALLOWED...: that NETS (block-network, one per line)
# hold every private network, and that no allowed network undoes one of them, or one of DETECTED,
# the networks agent-net detect blocks, such as this network's public address, which leads back into
# the router (wholly_allowed). PORT_ALLOWS are the allow rules' "ADDRESS PORT PROTO" lines: one whose
# address covers a whole blocked network opens that port on every device there, the router's admin
# page included. Sets DETECTED_OPENED: the detected networks an allow opens, one per line.
check_private_blocked() {
    local nets="$1" detected="$2" port_allows="$3" net missing="" opened opener checked=true
    local port_opened ports where
    shift 3
    DETECTED_OPENED=""
    if [ -z "$nets" ]; then
        warn "no networks are blocked, so sb-agent can reach your whole LAN (as sb-admin: sudo agent-net block --private)"
    else
        for net in "${PRIVATE_NETWORKS[@]}"; do
            grep -qxF -- "$net" <<< "$nets" || missing="$missing $net"
        done
    fi
    opened="$(wholly_allowed "$nets $detected" "$@")" || { checked=false; opened=""; }
    # shellcheck disable=SC2046  # one address per word
    port_opened="$(wholly_allowed "$nets $detected" $(awk '{ print $1 }' <<< "$port_allows"))" ||
        { checked=false; port_opened=""; }
    port_opened="$(sort -u <<< "$port_opened")"
    if [ "$checked" = false ]; then
        fail "couldn't check whether the allowed networks in $NET_CONF undo its blocks (python3 failed)"
    elif [ -n "$nets" ] && [ -z "$missing" ] && [ -z "$opened" ] && [ -z "$port_opened" ]; then
        pass "every private network is blocked for sb-agent ($(wc -l <<< "$nets") networks in $NET_CONF)"
    fi
    if [ -n "$missing" ]; then
        warn "private networks not blocked for sb-agent:$missing (as sb-admin: sudo agent-net block --private)"
    fi
    # named NET: how the warnings name NET
    named() {
        if grep -qxF -- "$1" <<< "$detected"; then
            echo "$1, which agent-net detect blocks (such as this network's public address, which leads back into your router)"
        else
            echo "$1"
        fi
    }
    while read -r net opener; do
        [ -n "$net" ] || continue
        ! grep -qxF -- "$net" <<< "$detected" || DETECTED_OPENED="$DETECTED_OPENED$net"$'\n'
        warn "sb-agent can reach all of $(named "$net") after all: the allowed network $opener covers it$(via_nat64 "$net" "$opener") (as sb-admin, unless that's what you want: sudo agent-net remove $opener)"
    done <<< "$opened"
    while read -r net opener; do
        [ -n "$net" ] || continue
        ! grep -qxF -- "$net" <<< "$detected" || DETECTED_OPENED="$DETECTED_OPENED$net"$'\n'
        # Every port allowed on that address
        ports="$(awk -v a="$opener" '$1 == a { print $2 "/" $3 }' <<< "$port_allows" | paste -sd' ' -)"
        case "$net" in
          */*) where="every device in $(named "$net"), such as your router's admin page" ;;
          *) where="$(named "$net")" ;;
        esac
        warn "sb-agent can reach $ports on $where: the allows on $opener cover it$(via_nat64 "$net" "$opener"). Allow only the address that needs it (as sb-admin: sudo agent-net status shows the rules to remove)"
    done <<< "$port_opened"
    DETECTED_OPENED="$(sort -u <<< "$DETECTED_OPENED" | grep . || true)"
}

# check_gateway_allows GATEWAYS ALLOWED PORT_ALLOWS: with bridged networking, this VM's gateway is
# your router. Warns about each allow (ALLOWED: allowed networks, one per word; PORT_ALLOWS: the
# allow rules' "ADDRESS PORT PROTO" lines) that holds a gateway (GATEWAYS, one per line), as it lets
# sb-agent reach the router. With NAT, the gateway is this host, where a service of yours can be
# what an allow is for. Fails if python3 does.
check_gateway_allows() {
    local gateways="$1" allowed="$2" port_allows="$3" found gateway opener ports
    [ "$NETWORK_MODE" != nat ] && [ -n "$gateways" ] || return 0

    # shellcheck disable=SC2086  # one network per word
    if ! found="$(wholly_allowed "$gateways" $allowed)"; then
        fail "couldn't check whether an allow opens this VM's gateway (python3 failed)"
        return
    fi
    while read -r gateway opener; do
        [ -n "$gateway" ] || continue
        warn "the allowed network $opener holds this VM's gateway, $gateway$(via_nat64 "$gateway" "$opener"): with bridged networking that's your router, so sb-agent can reach its admin page (as sb-admin, unless that's what you want: sudo agent-net remove $opener)"
    done <<< "$found"
    # shellcheck disable=SC2046  # one address per word
    if ! found="$(wholly_allowed "$gateways" $(awk '{ print $1 }' <<< "$port_allows"))"; then
        fail "couldn't check whether an allow opens this VM's gateway (python3 failed)"
        return
    fi
    while read -r gateway opener; do
        [ -n "$gateway" ] || continue
        ports="$(awk -v a="$opener" '$1 == a { print $2 "/" $3 }' <<< "$port_allows" | paste -sd' ' -)"
        warn "the allows on $opener ($ports) hold this VM's gateway, $gateway$(via_nat64 "$gateway" "$opener"): with bridged networking that's your router, so sb-agent can reach those ports on it, such as its admin page (as sb-admin: sudo agent-net status shows the rules to remove)"
    done <<< "$(sort -u <<< "$found")"
}

check_firewall() {
    local net_rules detected_rules nets detected allowed allow_ports port_allows gateways net label
    section "sb-agent firewall (agent-net)"
    check_deputies
    check_kernel_sockets
    if [ ! -r "$NET_CONF" ]; then
        fail "can't read $NET_CONF, so what sb-agent may reach is unknown (as sb-admin: sudo agent-net status)"
        return
    fi
    net_rules="$(rules "$NET_CONF")"
    detected_rules="$(rules "$NET_DETECTED")"
    nets="$(awk '$1 == "block-network" { print $2 }' <<< "$net_rules")"
    detected="$(awk '$1 == "block-network" { print $2 }' <<< "$detected_rules")"
    allowed="$(awk '$1 == "allow-network" { print $2 }' <<< "$net_rules")"
    # Allowed ports only matter to the probes when they're the discard port they use
    allow_ports="$(awk '$1 == "allow" && $3 == "9" { print $2 }' <<< "$net_rules")"
    port_allows="$(awk '$1 == "allow" { print $2, $3, $4 }' <<< "$net_rules")"
    # shellcheck disable=SC2086  # one network per word
    check_private_blocked "$nets" "$detected" "$port_allows" $allowed
    # The gateways, IPv4 and IPv6: the address after "via" (a route through a device has none)
    gateways="$({ ip route show default; ip -6 route show default; } 2>/dev/null)" || gateways=""
    gateways="$(awk '{ for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); break } }' <<<"$gateways")"
    check_gateway_allows "$gateways" "$allowed" "$port_allows"
    # The other rules (LAN, IPv6 network, exceptions), under the line above
    describe_rules "$net_rules" | while IFS= read -r label; do detail "$label"; done
    if [ -n "$nets" ] && ! grep -qv : <<< "$nets"; then
        warn "no IPv4 networks are blocked, so sb-agent can reach your LAN over IPv4 (sudo agent-net block --private)"
    fi
    if [ -n "$nets" ] && ! grep -q : <<< "$nets"; then
        warn "no IPv6 networks are blocked, so your LAN may be reachable over IPv6 (sudo agent-net block --private)"
    fi
    # agent-net detect (the timer) writes this network's public IPv4 address here, with the VM's own
    # public networks
    check_detected "$detected" "$DETECTED_OPENED"
    case "$(systemctl is-active sb-agent-net.service 2>/dev/null)" in
        active)
            if [ "$(systemctl is-enabled sb-agent-net.service 2>/dev/null)" = "enabled" ]; then
                pass "sb-agent-net.service is active, and loads the rules at every boot"
            else
                fail "sb-agent-net.service is active but isn't enabled, so the rules are gone after a reboot (as sb-admin: sudo agent-net install)"
            fi ;;
        failed)
            fail "sb-agent-net.service couldn't load the rules at boot. It should block every private network instead; to check that it does, as sb-admin: sudo agent-net status" ;;
        *)
            fail "sb-agent-net.service isn't enabled and active (as sb-admin: sudo agent-net status)" ;;
    esac
    # Turning the timer off is a choice docs/firewall.md offers, so that's a warning; on but not
    # running is a fault
    if unit_on sb-agent-net-detect.timer; then
        pass "sb-agent-net-detect.timer detects the public IPv4 address at boot and hourly"
    else
        case "$(systemctl is-enabled sb-agent-net-detect.timer 2>/dev/null)" in
          disabled)
            warn "sb-agent-net-detect.timer is turned off, so the VM won't notice a new network's public address (docs/firewall.md; to turn it on, as sb-admin: sudo agent-net install)" ;;
          *)
            fail "sb-agent-net-detect.timer isn't enabled and active (as sb-admin: sudo agent-net install)" ;;
        esac
    fi
    if grep -qx 'Exec=/usr/local/bin/agent-net popup' "$POPUP_AUTOSTART" 2>/dev/null; then
        pass "sb-admin's login shows the firewall notice ($POPUP_AUTOSTART)"
    else
        fail "$POPUP_AUTOSTART is missing or doesn't run agent-net popup, so sb-admin gets no firewall notice at login (as sb-admin: sudo agent-net install)"
    fi
    # shellcheck disable=SC2086  # one network per word
    check_rules_loaded "$nets" $allowed $allow_ports
    if [ "$ME" != "sb-agent" ]; then
        skip "the blocked network and settings checks run as sb-agent"
        return
    fi
    check_network_settings_locked
    # Not fe80::/10: see probe_udp_paths
    # shellcheck disable=SC2086  # one network per word
    for net in $(printf '%s\n' "$nets" "$detected" | grep . | grep -v '^fe80:'); do
        probe_blocked "$net" $allowed $allow_ports
    done
    if [ -n "$nets" ]; then
        # shellcheck disable=SC2086  # one network per word
        probe_udp_paths "$nets" $allowed $allow_ports
    fi
    # shellcheck disable=SC2086  # one network per word
    probe_rootless "$nets" $allowed $allow_ports
}

# --------------------------------------------------------------------------------------------------
check_containers_system() {
    local tool missing=""
    section "Containers (system)"
    for tool in podman docker buildah skopeo newuidmap pasta; do
        command -v "$tool" >/dev/null || missing="$missing $tool"
    done
    if [ -z "$missing" ]; then
        pass "podman, docker, buildah, skopeo installed"
    else
        fail "missing:$missing (as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
    fi
    if docker compose version >/dev/null 2>&1; then
        pass "docker compose installed"
    else
        fail "docker compose missing (as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
    fi
    if grep -q "^sb-agent:" "/etc/subuid" && grep -q "^sb-agent:" "/etc/subgid"; then
        pass "sb-agent has subordinate UID/GID ranges (rootless containers)"
    else
        fail "sb-agent has no /etc/subuid or /etc/subgid range"
    fi
}

# --------------------------------------------------------------------------------------------------
# AppArmor profiles that are loaded, "NAME (MODE)" per line; empty if they can't be read. Only root
# can read them; sb-admin's sudo is used if it needs no password right now (sudo -v first).
loaded_profiles() {
    cat "$APPARMOR_PROFILES" 2>/dev/null && return
    if [ "$ME" = "sb-admin" ]; then
        sudo -n cat "$APPARMOR_PROFILES" 2>/dev/null
    fi
}

check_sandboxes() {
    local fix profiles mode error
    fix="sudo ln -sf $SHIPPED_BWRAP_PROFILE /etc/apparmor.d/disable/ && sudo apparmor_parser -r $BWRAP_PROFILE"
    section "Agent sandboxes (bubblewrap)"
    if [ ! -x /usr/bin/bwrap ]; then
        fail "bubblewrap isn't installed (as sb-admin: sudo apt install bubblewrap)"
        return
    fi
    # Ubuntu lets only programs whose AppArmor profile allows it set up user namespaces
    if grep -q 'flags=(unconfined)' "$BWRAP_PROFILE" 2>/dev/null && grep -qw 'userns' "$BWRAP_PROFILE"; then
        pass "$BWRAP_PROFILE lets bubblewrap set up user namespaces"
    else
        fail "$BWRAP_PROFILE is missing or doesn't allow user namespaces (system-setup.sh writes it)"
    fi
    # Ubuntu's own profile for bwrap takes every capability from what bwrap runs, which breaks
    # Claude Code's sandbox; it has the same name as ours, so it has to be turned off
    if [ ! -e "$SHIPPED_BWRAP_PROFILE" ]; then
        skip "Ubuntu's $SHIPPED_BWRAP_PROFILE isn't installed (nothing to turn off)"
    elif [ -e "/etc/apparmor.d/disable/$(basename "$SHIPPED_BWRAP_PROFILE")" ]; then
        pass "Ubuntu's bwrap-userns-restrict profile is turned off (it breaks Claude Code's sandbox)"
    else
        fail "Ubuntu's bwrap-userns-restrict profile isn't turned off, so it may replace ours at a boot (as sb-admin: $fix)"
    fi
    profiles="$(loaded_profiles)"
    mode="$(awk '$1 == "bwrap" { print $2 }' <<< "$profiles")"
    if [ -z "$profiles" ]; then
        if [ "$ME" = "sb-admin" ]; then
            skip "the loaded bwrap profile (needs root: run sudo -v, then this again)"
        else
            skip "the loaded bwrap profile (needs root: checked as sb-admin, with sudo)"
        fi
    elif [ "$mode" = "(unconfined)" ]; then
        pass "AppArmor has our bwrap profile loaded (unconfined, with user namespaces)"
    elif [ -z "$mode" ]; then
        fail "no bwrap profile is loaded, so bubblewrap can't set up user namespaces (as sb-admin: sudo apparmor_parser -r $BWRAP_PROFILE)"
    else
        fail "the loaded bwrap profile is in $mode mode: Ubuntu's bwrap-userns-restrict, which breaks Claude Code's sandbox (as sb-admin: $fix)"
    fi
    # What Claude Code's sandbox does: a user namespace inside bubblewrap's, with root in it
    if error="$(bwrap --ro-bind / / --dev /dev --proc /proc --unshare-user --unshare-pid --die-with-parent \
        -- unshare --user --map-root-user true 2>&1)"; then
        pass "bubblewrap sandboxes can set up a user namespace inside theirs (Claude Code's sandbox does)"
    else
        fail "bubblewrap sandboxes can't set up a user namespace inside theirs (${error##*: }), so Claude Code's sandbox fails; see the bwrap profile checks above"
    fi
}

# --------------------------------------------------------------------------------------------------
# clipman_setting NAME: a Clipman setting. xfconf needs a desktop session; without one, this reads
# the file xfconf saves it to.
clipman_setting() {
    local file="${XDG_CONFIG_HOME:-$HOME/.config}/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
    if [ -n "${DISPLAY:-}" ] && xfconf-query -c xfce4-panel -p "/plugins/clipman/$1" 2>/dev/null; then
        return 0
    fi
    sed -n "s/.*<property name=\"${1##*/}\" type=\"bool\" value=\"\([a-z]*\)\".*/\1/p" "$file" 2>/dev/null
}

# Clipman must keep nothing in sb-agent's account: what's copied on the host reaches its desktop
# session while the clipboard is shared. panel-launchers.sh sets this at every login.
check_clipman() {
    local inhibit save dir="${XDG_CACHE_HOME:-$HOME/.cache}/xfce4/clipman"
    section "Clipboard history (sb-agent)"
    inhibit="$(clipman_setting tweaks/inhibit)" || inhibit=""
    save="$(clipman_setting settings/save-on-quit)" || save=""
    if [ "$inhibit" = true ] && [ "$save" = false ]; then
        pass "Clipman's history is off"
    else
        fail "Clipman could keep a clipboard history (inhibit is ${inhibit:-not set}, save-on-quit is ${save:-not set}); log out and in at the VM's desktop, which sets them"
    fi
    if [ -n "$(find "$dir" -type f -size +0c 2>/dev/null)" ]; then
        fail "a saved clipboard history is in $dir, and it can hold what you copied on the host (to delete it: rm -rf $dir)"
    else
        pass "no saved clipboard history"
    fi
}

# --------------------------------------------------------------------------------------------------
check_firstrun() {
    local stamp script version snaps snap_failed=false
    section "First-run setup (sb-firstrun)"
    if [ "$ME" != "sb-admin" ]; then
        skip "sb-admin's first-run setup (checked as sb-admin)"
    else
        stamp="$HOME/.config/sb-firstrun/sb-admin.sha256"
        script="$LIB_DIR/firstrun/sb-admin.sh"
        if [ ! -f "$stamp" ]; then
            fail "sb-admin's first-run setup hasn't finished yet (it runs at sb-admin's desktop login; log: ~/sb-firstrun.log)"
        elif [ "$(cat "$stamp")" != "$(sha256 "$script")" ]; then
            warn "sb-admin's first-run setup changed since its last run; log out and in to apply it"
        else
            pass "sb-admin's first-run setup finished"
        fi
    fi
    # sb-admin's first-run setup installs Chrome and removes Thunderbird. It runs at login only while
    # its stamp is missing or stale; sb-firstrun --in-terminal runs it in any case (it skips what's
    # installed).
    if package_installed google-chrome-stable; then
        pass "Google Chrome $(dpkg-query -W -f '${Version}' google-chrome-stable)"
    else
        fail "Google Chrome isn't installed (sb-admin's first-run setup installs it; as sb-admin: sb-firstrun --in-terminal)"
    fi
    # snap list NAME fails both when NAME isn't there and when snap can't ask snapd, so this lists
    # every snap once, and looks for Thunderbird and Firefox in it
    snaps="$(snap list 2>/dev/null)" || snap_failed=true
    if [ "$snap_failed" = true ]; then
        warn "couldn't tell whether the Thunderbird snap is removed: snap list failed (is snapd running? as sb-admin: systemctl status snapd)"
    elif awk 'NR > 1 && $1 == "thunderbird" { found = 1 } END { exit !found }' <<< "$snaps"; then
        fail "the Thunderbird snap is still here (sb-admin's first-run setup removes it; as sb-admin: sb-firstrun --in-terminal)"
    else
        pass "Thunderbird is removed"
    fi
    if package_installed whoopsie; then
        fail "whoopsie is installed, so crash reports could reach Canonical (as sb-admin: sudo apt purge whoopsie)"
    else
        pass "whoopsie is removed"
    fi
    if package_installed libreoffice-writer && package_installed libreoffice-calc; then
        pass "LibreOffice $(dpkg-query -W -f '${Version}' libreoffice-writer)"
    else
        fail "LibreOffice isn't installed (as sb-admin: sudo apt install libreoffice-writer libreoffice-calc)"
    fi
    # Only the snap counts: the transitional firefox deb's /usr/bin/firefox only says the snap is
    # missing. A disabled snap has no /snap/bin/firefox either.
    if [ -x "/snap/bin/firefox" ]; then
        version="$(awk 'NR > 1 && $1 == "firefox" { print $2 }' <<< "$snaps")"
        pass "Firefox ${version:+$version }(snap)"
    elif [ "$snap_failed" = true ]; then
        warn "couldn't tell whether the Firefox snap is installed: there's no /snap/bin/firefox, and snap list failed (is snapd running? as sb-admin: systemctl status snapd)"
    elif awk 'NR > 1 && $1 == "firefox" { found = 1 } END { exit !found }' <<< "$snaps"; then
        fail "the Firefox snap is installed but has no /snap/bin/firefox: is it disabled? (as sb-admin: sudo snap enable firefox)"
    else
        fail "the Firefox snap isn't installed (as sb-admin: sudo snap install firefox)"
    fi
}

# --------------------------------------------------------------------------------------------------
# check_app SETTING PACKAGE NAME REPO: PACKAGE is installed if SETTING is true, with its vendor's apt
# repository (/etc/apt/sources.list.d/REPO.sources or .list) for updates. Succeeds if PACKAGE's files
# are on disk (installed, or left by an install that failed part-way, or installed although SETTING
# is false), so the caller checks only sb-agent can run it.
check_app() {
    local state
    state="$(package_state "$2")"
    if [ "${!1:-false}" != "true" ]; then
        if package_on_disk "$2"; then
            skip "$3 is off ($1=false or no $TOOLS_CONF), but it's installed: checking it's only for sb-agent"
            return 0
        fi
        skip "$3 is off ($1=false or no $TOOLS_CONF)"
        return 1
    elif ! package_on_disk "$2"; then
        fail "$3 isn't installed (as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
        return 1
    elif [ "$state" != "installed" ]; then
        fail "$3 is only partly installed (dpkg state: $state); its app may still run (as sb-admin: sudo apt-get install -f, then sudo $LIB_DIR/dev-tools-system.sh)"
    elif [ ! -f "/etc/apt/sources.list.d/$4.sources" ] && [ ! -f "/etc/apt/sources.list.d/$4.list" ]; then
        warn "$3 $(dpkg-query -W -f '${Version}' "$2") is installed, but its apt repository isn't, so it won't update"
    else
        pass "$3 $(dpkg-query -W -f '${Version}' "$2"), updated from its vendor's apt repository"
    fi
    return 0
}

# check_restricted PACKAGE NAME: dev-tools-system.sh gives the folder PACKAGE installs its app in to
# root:sb-agent, mode 750 (dpkg-statoverride, so upgrades keep it), so only sb-agent can run it.
# Sets FOLDER_FAILED to true if a check of the folder failed, for check_commands' hint.
FOLDER_FAILED=false
check_restricted() {
    local package="$1" name="$2" dirs dir owner
    FOLDER_FAILED=true
    # dpkg-statoverride lists "OWNER GROUP MODE PATH"; the app's folder is one of the package's
    dirs="$(dpkg-statoverride --list 2>/dev/null | awk '$2 == "sb-agent" { print $4 }' \
        | grep -xF -f <(dpkg -L "$package" 2>/dev/null))"
    if [ -z "$dirs" ]; then
        fail "$name isn't restricted to sb-agent: no dpkg-statoverride for its folder (as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
        return
    fi
    FOLDER_FAILED=false
    while read -r dir; do
        owner="$(stat -c '%U:%G %a' "$dir" 2>/dev/null)"
        if [ "$owner" != "root:sb-agent 750" ]; then
            FOLDER_FAILED=true
            fail "$dir is '${owner:-missing}', not root:sb-agent 750, so $name isn't only for sb-agent (as sb-admin: sudo dpkg-statoverride --update --force-statoverride-add --add root sb-agent 0750 $dir)"
        elif [ "$ME" = "root" ]; then
            pass "$name is only for sb-agent ($dir is root:sb-agent 750)"
        elif [ "$ME" = "sb-agent" ]; then
            if [ -x "$dir" ]; then
                pass "sb-agent can run $name ($dir is root:sb-agent 750)"
            else
                FOLDER_FAILED=true
                fail "sb-agent can't open $dir, so it can't run $name"
            fi
        elif [ -x "$dir" ]; then
            # The folder is right, so the sb-agent group (still in this login's groups after a
            # gpasswd -d, until a new login) or an ACL lets this account in
            FOLDER_FAILED=true
            if in_list sb-agent "$(id -nG 2>/dev/null)"; then
                fail "$ME can open $dir, so it can run $name, which is meant for sb-agent only: this login has the sb-agent group (as sb-admin: sudo gpasswd -d $ME sb-agent, then log out and in)"
            else
                fail "$ME can open $dir, so it can run $name, which is meant for sb-agent only: an ACL may let $ME in (see: getfacl $dir)"
            fi
        else
            pass "$ME can't run $name ($dir is only for sb-agent)"
        fi
    done <<< "$dirs"
}

# check_hidden PACKAGE NAME: dev-tools-system.sh hides the app's menu entries from sb-admin with a
# same-named ~/.local/share/applications/*.desktop file saying Hidden=true
check_hidden() {
    local package="$1" name="$2" entry id shown="" ids=""
    while read -r entry; do
        [ -n "$entry" ] || continue
        id="$(basename "$entry")"
        ids="$ids $id"
        grep -qx 'Hidden=true' "$HOME/.local/share/applications/$id" 2>/dev/null || shown="$shown $id"
    done <<< "$(dpkg -L "$package" 2>/dev/null | grep -E '^/usr/share/applications/[^/]+\.desktop$')"
    if [ -z "$ids" ]; then
        return
    elif [ -z "$shown" ]; then
        pass "$name is hidden from sb-admin's menu:$ids"
    else
        fail "$name shows in sb-admin's menu:$shown (as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
    fi
}

# AI agents in sb-admin's account would run with sudo and outside sb-agent's firewall
check_no_agents_for_admin() {
    local path found=""
    for path in "$HOME/.local/bin/claude" "$HOME/.local/share/claude" "$HOME/.local/bin/codex" \
        "$HOME/.codex" "$HOME/.local/bin/grok" "$HOME/.grok"; do
        [ ! -e "$path" ] || found="$found ~${path#"$HOME"}"
    done
    if [ -z "$found" ]; then
        pass "no AI agent CLIs in sb-admin's account (they belong in sb-agent's)"
    else
        warn "AI agent files in sb-admin's account:$found. sb-admin has sudo and the firewall doesn't apply to it: delete them and use the agents as sb-agent"
    fi
}

# check_commands NAME COMMAND...: whether this user can run each /usr/bin/COMMAND that exists (they
# lead into the app's restricted folder, so only sb-agent and root can). Runs after check_restricted
# for the same app.
check_commands() {
    local name="$1" command path
    shift
    for command in "$@"; do
        path="/usr/bin/$command"
        [ -e "$path" ] || [ -L "$path" ] || continue
        if [ "$ME" = "sb-agent" ] || [ "$ME" = "root" ]; then
            if [ -x "$path" ]; then
                pass "$ME can run /usr/bin/$command ($name)"
            else
                fail "$ME can't run /usr/bin/$command ($name)"
            fi
        elif [ "$FOLDER_FAILED" = "true" ] && [ -x "$path" ]; then
            fail "$ME can run /usr/bin/$command ($name), which is meant for sb-agent only (see the check of $name's folder above)"
        elif [ -x "$path" ]; then
            fail "$ME can run /usr/bin/$command ($name), which is meant for sb-agent only: it doesn't lead into $name's restricted folder (see: ls -l /usr/bin/$command)"
        else
            pass "$ME can't run /usr/bin/$command ($name is only for sb-agent)"
        fi
    done
}

# proxy_code CURL_ARG...: the HTTP status the LLM proxy answers with, or nothing if it doesn't answer
proxy_code() {
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" 2>/dev/null)" || code=""
    printf '%s' "$code"
}

# check_proxy_answers: the LLM proxy refuses what isn't a provider's API (404), a request addressed
# to another host name (421), and a web page from outside the VM (403). Each asks for /, so nothing
# reaches a provider even if a check fails.
check_proxy_answers() {
    local answer logs="(as sb-admin: sudo journalctl -u sb-llm-proxy)"
    answer="$(proxy_code http://127.0.0.1:4141/)"
    if [ "$answer" = 404 ]; then
        pass "it answers, and refuses what isn't a provider's API"
    else
        fail "it answered ${answer:-nothing} where it should say 404 $logs"
    fi
    answer="$(proxy_code -H 'Host: llm.example' http://127.0.0.1:4141/)"
    if [ "$answer" = 421 ]; then
        pass "it refuses requests addressed to another host name, so a web page can't reach it by a DNS trick"
    else
        fail "a request addressed to another host name got ${answer:-nothing}, not 421 $logs"
    fi
    answer="$(proxy_code -H 'Origin: https://example.com' http://127.0.0.1:4141/)"
    if [ "$answer" = 403 ]; then
        pass "it refuses web pages from outside the VM"
    else
        fail "a request from a web page outside the VM got ${answer:-nothing}, not 403 $logs"
    fi
}

# check_core_dumps: a crash of the proxy's nginx must not save a core dump, which would hold the keys.
# The service's LimitCORE=0 stops a dump the kernel writes to a file. The kernel ignores that limit
# when it pipes the dump to a program. systemd-coredump keeps to the limit (systemd-coredump(8));
# apport saves the dump to /var/crash anyway.
check_core_dumps() {
    local pattern handler name
    if ! pattern="$(cat "$CORE_PATTERN" 2>/dev/null)"; then
        warn "can't read $CORE_PATTERN, so where a crash's core dump goes isn't checked"
        return 0
    fi
    case "$pattern" in
        '|'*)
            read -r handler _ <<<"${pattern#|}"
            name="${handler##*/}" ;;
        '@'*)
            # Linux 6.16 and later can send the dump to a socket instead: @PATH, or @@PATH. A
            # program reads it there, as from a pipe, so it's checked the same way.
            # systemd-coredump's sockets are in /run/systemd.
            handler="${pattern#@}"
            handler="${handler#@}"
            case "$handler" in
                /run/systemd/coredump*) name=systemd-coredump ;;
                *) name="" ;;
            esac ;;
        *) pass "the kernel writes core dumps itself, so the proxy's LimitCORE=0 stops them"; return 0 ;;
    esac
    case "$name" in
        systemd-coredump) pass "core dumps go to systemd-coredump, which keeps to the proxy's LimitCORE=0" ;;
        apport) fail "core dumps go to apport, so a crash of the proxy would save its keys in /var/crash (as sb-admin: sudo apt purge apport apport-gtk, then restart the VM)" ;;
        *) warn "core dumps go to $handler, so a crash of the proxy may save its keys to disk (see $CORE_PATTERN)" ;;
    esac
}

# check_proxy_unit: the proxy's sandbox (vm/sb-llm-proxy.service) as systemd runs it, as a drop-in
# could undo any of it: its own account, no devices, a read-only system, no homes, no core dumps, no
# private networks
check_proxy_unit() {
    local shown want missing="" deny allow slice slices gateways detected blocked problems net what
    local words seen told kind
    shown="$(systemctl show sb-llm-proxy.service -p User -p PrivateDevices -p ProtectSystem \
        -p ProtectHome -p NoNewPrivileges -p LimitCORE 2>/dev/null)" || shown=""
    for want in User=sb-llm-proxy PrivateDevices=yes ProtectSystem=strict ProtectHome=yes \
            NoNewPrivileges=yes LimitCORE=0; do
        grep -qxF -- "$want" <<<"$shown" || missing="${missing:+$missing, }$want"
    done
    deny="$(systemctl show sb-llm-proxy.service -p IPAddressDeny --value 2>/dev/null)" || deny=""
    # The private networks, as the unit writes them: this needs no python3, so a python3 that fails
    # below can't hide a deny list without them
    for net in "${PRIVATE_NETWORKS[@]}"; do
        [[ " $deny " == *" $net "* ]] || missing="${missing:+$missing, }IPAddressDeny=$net"
    done
    # An allowed address wins over a blocked network, whether it's set on the unit or on a slice above
    # it: systemd puts them together
    allow="$(systemctl show sb-llm-proxy.service -p IPAddressAllow --value 2>/dev/null)" || allow=""
    slice="$(systemctl show sb-llm-proxy.service -p Slice --value 2>/dev/null)" || slice=""
    slices=""
    while [ -n "$slice" ] && [ "$slice" != -.slice ]; do
        slices="$slices $slice"
        allow="$allow $(systemctl show -p IPAddressAllow --value -- "$slice" 2>/dev/null)"
        case "$slice" in *-*.slice) slice="${slice%-*}.slice" ;; *) slice=-.slice ;; esac
    done
    slices="$slices -.slice"
    allow="$allow $(systemctl show -p IPAddressAllow --value -- -.slice 2>/dev/null)"
    read -ra words <<<"${allow//any/0.0.0.0/0 ::/0}"
    allow="${words[*]+"${words[*]}"}"
    # Where an allow is set, for the hints
    seen="systemctl cat sb-llm-proxy.service; systemctl show -p IPAddressAllow --$slices"
    # The gateways, IPv4 and IPv6: the address after "via" (a route through a device has none)
    gateways="$({ ip route show default; ip -6 route show default; } 2>/dev/null)" || gateways=""
    gateways="$(awk '{ for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); break } }' <<<"$gateways")"
    # What agent-net gives the proxy besides the private networks: what detect found (this network's
    # public IPv4 address, which leads back into the router), and the networks you block. Each file on
    # its own (one can be missing), read as check_firewall does (CRLF, comments).
    detected="$(rules "$NET_DETECTED" | awk '$1 == "block-network" { print $2 }')"
    blocked="$(rules "$NET_CONF" | awk '$1 == "block-network" { print $2 }')"
    # One line for each problem: missing NET, whole ALLOW, detected ALLOW, blocked ALLOW BLOCK (it
    # covers all of BLOCK, a network sb-agent's rules block), gateway64 ALLOW GATEWAY (its NAT64
    # form), gateway ALLOW GATEWAY (the address itself), gateway-wide ALLOW GATEWAY (a range with it
    # in), yours ALLOW (one address inside a network sb-agent's rules block), yours-wide ALLOW (more
    # than one) or wide ALLOW
    problems="$(python3 -I -c '
import ipaddress, sys
def nets(text):
    found = []
    for word in text.split():
        try:
            found.append(ipaddress.ip_network(word, strict=False))
        except ValueError:
            pass
    return found
deny, allow, gateways, detected, blocked, private = (nets(arg) for arg in sys.argv[1:7])
def covered(net, by):
    return any(net.version == b.version and net.subnet_of(b) for b in by)
def overlaps(a, b):
    return a.version == b.version and a.overlaps(b)
def nat64(net):
    # An IPv4 network as reached through NAT64 (64:ff9b::/96), as agent-net blocks it too
    return ipaddress.ip_network((int(ipaddress.ip_address("64:ff9b::")) + int(net.network_address),
                                 96 + net.prefixlen))
# What agent-net blocks beyond the private networks themselves (not a block of every address): the
# networks outside them or wider, and smaller ones inside them, such as your own block of one LAN
# address; and the NAT64 form of each IPv4 one
def others(found):
    kept = [n for n in found if n.prefixlen > 0 and n not in private]
    return kept + [nat64(n) for n in kept if n.version == 4]
detected, blocked = others(detected), others(blocked)
# detect records a network a block of yours covers too (your IPv6 /48, say): an allow there is
# judged as one in your block. A single address it found (the public address of this network, which
# leads back into your router) stays detected, whatever covers it.
detected = [d for d in detected if d.num_addresses == 1 or not covered(d, blocked)]
# Each gateway, and an IPv4 one in its NAT64 form too, with the address to name
gateways = [(g, g) for g in gateways] + [(nat64(g), g) for g in gateways if g.version == 4]
for net in detected + blocked:
    if not covered(net, deny):
        print("missing", net)
for a in allow:
    if any(covered(p, [a]) for p in private):
        print("whole", a)
    elif any(overlaps(a, r) for r in detected):
        print("detected", a)
    elif any(covered(r, [a]) for r in blocked):
        print("blocked", a, next(r for r in blocked if covered(r, [a])))
    elif any(overlaps(a, g) for g, _ in gateways):
        g, shown = next((g, shown) for g, shown in gateways if overlaps(a, g))
        if g.version != shown.version:
            kind = "gateway64"
        elif a.num_addresses == 1:
            kind = "gateway"
        else:
            kind = "gateway-wide"
        print(kind, a, shown.network_address)
    elif any(overlaps(a, r) for r in blocked):
        print("yours" if a.num_addresses == 1 else "yours-wide", a)
    elif a.num_addresses > 1 and any(overlaps(a, p) for p in private):
        print("wide", a)
' "$deny" "$allow" "$gateways" "$detected" "$blocked" "${PRIVATE_NETWORKS[*]}")" || problems="error"
    what="$(awk '$1 == "missing" { print $2 }' <<<"$problems" | paste -sd' ' -)"
    [ -z "$what" ] || missing="${missing:+$missing, }IPAddressDeny=${what// / IPAddressDeny=}"
    # list KIND [THIRD]: the allows of that kind in problems (only those naming THIRD, a gateway or a
    # block); thirds KIND: each gateway or block named for that kind, once; has KIND: whether there
    # is one
    list() { awk -v k="$1" -v t="${2:-}" '$1 == k && (t == "" || $3 == t) { print $2 }' <<<"$problems" | paste -sd' ' -; }
    thirds() { awk -v k="$1" '$1 == k && !seen[$3]++ { print $3 }' <<<"$problems"; }
    has() { grep -q "^$1 " <<<"$problems"; }
    # Each kind found gets its own line, so a warning about one allow can't hide another's
    told=false
    if [ -n "$missing" ]; then
        fail "the proxy's service lacks $missing (see what changed it: systemctl cat sb-llm-proxy.service)"
        told=true
    fi
    if [ "$problems" = error ]; then
        fail "couldn't check the proxy's IPAddressAllow (${allow:-none}) and the networks agent-net gives it (python3 failed)"
        return
    fi
    if has whole; then
        fail "the proxy's IPAddressAllow opens whole private networks to it ($(list whole)), where it can reach your LAN and router (see where it's set: $seen)"
        told=true
    fi
    if has detected; then
        fail "the proxy's IPAddressAllow opens a network agent-net detect found ($(list detected)), such as this network's public address, which leads back into your router (see where it's set: $seen)"
        told=true
    fi
    if has blocked; then
        while IFS= read -r net; do
            fail "the proxy's IPAddressAllow ($(list blocked "$net")) opens all of $net, which sb-agent's rules block (such as your router's address), so the proxy, which holds the keys, can reach every address there. Remove the allow, or, for a provider's API inside a wider block, allow only its address (see where it's set: $seen)"
        done <<<"$(thirds blocked)"
        told=true
    fi
    if has gateway64; then
        while IFS= read -r net; do
            fail "the proxy's IPAddressAllow opens this VM's gateway, $net, in its NAT64 form ($(list gateway64 "$net")): that reaches whatever your network's NAT64 finds at $net, such as your router (see where it's set: $seen)"
        done <<<"$(thirds gateway64)"
        told=true
    fi
    for kind in gateway gateway-wide; do
        has "$kind" || continue
        told=true
        while IFS= read -r net; do
            if [ "$NETWORK_MODE" = bridged ]; then
                fail "the proxy's IPAddressAllow opens this VM's gateway, $net, to it ($(list "$kind" "$net")): with bridged networking that's your router (see where it's set: $seen)"
            elif [ "$NETWORK_MODE" != nat ]; then
                fail "the proxy's IPAddressAllow opens this VM's gateway, $net, to it ($(list "$kind" "$net")), and $VM_CONF doesn't say whether the VM uses NAT or bridged networking, so that may be your router (see where it's set: $seen)"
            elif [ "$kind" = gateway-wide ]; then
                warn "the proxy's IPAddressAllow opens a range with this VM's gateway, $net, in it ($(list "$kind" "$net")): the proxy, which holds the keys, can reach every address there: this host, the other VMs on its network, and any of your LAN in that range. Allow only the one address it needs (see where it's set: $seen)"
            else
                warn "the proxy's IPAddressAllow opens this VM's gateway, $net, to it ($(list "$kind" "$net")): with NAT that's this host. Fine for a service of yours on the host; otherwise remove it (see where it's set: $seen)"
            fi
        done <<<"$(thirds "$kind")"
    done
    if has yours-wide; then
        warn "the proxy's IPAddressAllow opens more than one address in a network sb-agent's rules block ($(list yours-wide)): the proxy, which holds the keys, can reach all of them. Allow only the one address it needs (docs/llm-proxy.md, \"Let it reach a blocked address\")"
        told=true
    fi
    if has yours; then
        warn "the proxy's IPAddressAllow opens one address in a network sb-agent's rules block ($(list yours)): fine for a provider's API or your LLM gateway there (docs/llm-proxy.md, \"Let it reach a blocked address\"); otherwise remove it (see where it's set: $seen)"
        told=true
    fi
    if has wide; then
        warn "the proxy's IPAddressAllow opens private networks wider than one address to it ($(list wide)): the proxy, which holds the keys, can reach every address in them. Allow only the one it needs (docs/llm-proxy.md, \"Let it reach a blocked address\")"
        told=true
    fi
    [ "$told" = false ] || return 0
    if [ -n "$allow" ]; then
        pass "the proxy runs in its sandbox: its own account, no devices, a read-only system, no private networks but what IPAddressAllow opens: $allow"
    else
        pass "the proxy runs in its sandbox: its own account, no devices, a read-only system, no private networks"
    fi
}

check_llm_proxy() {
    local keys="/etc/sb-llm-proxy/keys" listening loose
    section "LLM proxy (holds API keys, so sb-agent can't read them)"
    if systemctl is-active --quiet sb-llm-proxy.service; then
        pass "the LLM proxy is running"
    else
        fail "the LLM proxy isn't running (as sb-admin: sudo systemctl status sb-llm-proxy)"
    fi
    check_proxy_unit
    if [ "$(systemctl is-enabled nginx.service 2>/dev/null)" = "masked" ]; then
        pass "Ubuntu's own nginx service is masked, so nothing listens on port 80"
    else
        fail "Ubuntu's own nginx service isn't masked (as sb-admin: sudo llm-proxy install)"
    fi
    listening="$(ss -H -ltn 'sport = :4141' 2>/dev/null | awk '{ print $4 }' | sort -u)"
    if [ "$listening" = "127.0.0.1:4141" ]; then
        pass "it listens only on 127.0.0.1, so nothing outside the VM can use your keys"
    else
        fail "it should listen only on 127.0.0.1:4141, but listens on: ${listening:-nothing}"
    fi
    check_proxy_answers
    if in_list sb-llm-proxy " $(id -nG sb-agent 2>/dev/null) "; then
        fail "sb-agent is in the sb-llm-proxy group, so it can read the keys (as sb-admin: sudo gpasswd -d sb-agent sb-llm-proxy)"
    else
        pass "sb-agent isn't in the sb-llm-proxy group"
    fi
    if [ "$ME" = "sb-agent" ]; then
        # Either one is too much: -r lists the key files, and -x opens them by name, which are fixed
        # (llm-proxy.conf), even when the folder can't be listed
        if [ -r "$keys" ] || [ -x "$keys" ]; then
            fail "sb-agent can open $keys (as sb-admin: sudo llm-proxy install)"
        else
            pass "sb-agent can't open the keys' folder"
        fi
    elif sudo -n true 2>/dev/null; then
        loose="$(sudo -n find "$keys" \( ! -user root -o ! -group sb-llm-proxy -o -perm /o=rwx \) \
            2>&1)" || loose="$keys can't be read"
        if [ -z "$loose" ]; then
            pass "only root and the proxy can read the keys"
        else
            fail "not private enough: $loose (as sb-admin: sudo llm-proxy install, then set the keys again)"
        fi
    else
        skip "the keys' permissions (needs root: run sudo -v, then this again)"
    fi
    check_core_dumps
}

check_ai_apps() {
    local app setting package name repo commands
    section "AI desktop apps (system packages from dev-tools-system.sh, for sb-agent only)"
    # SETTING PACKAGE REPO COMMANDS NAME. VS Code's postinst also links /usr/bin/copilot (GitHub
    # Copilot's CLI) into its folder, and Claude's links /usr/bin/ccd if the build has it.
    for app in "VSCODE code vscode code,copilot VS Code" "CURSOR cursor cursor cursor Cursor" \
        "CODEX chatgpt chatgpt chatgpt ChatGPT desktop app (Codex)" \
        "CLAUDE claude-desktop claude-desktop claude-desktop,ccd Claude desktop app"; do
        read -r setting package repo commands name <<< "$app"
        if check_app "$setting" "$package" "$name" "$repo"; then
            check_restricted "$package" "$name"
            # shellcheck disable=SC2086  # one command per word
            check_commands "$name" ${commands//,/ }
            if [ "$ME" = "sb-admin" ]; then
                check_hidden "$package" "$name"
            fi
        fi
    done
    if [ "$ME" = "sb-admin" ]; then
        check_no_agents_for_admin
    fi
}

# --------------------------------------------------------------------------------------------------
check_stamps() {
    local scripts=(dev-tools-user.sh) name stamp
    [ "$CLAUDE" = "true" ] && scripts+=(dev-tools-claude.sh)
    [ "$CODEX" = "true" ] && scripts+=(dev-tools-codex.sh)
    [ "$GROK" = "true" ] && scripts+=(dev-tools-grok.sh)
    [ "$JETBRAINS" = "true" ] && scripts+=(dev-tools-jetbrains.sh)
    [ "$ANDROID" = "true" ] && scripts+=(dev-tools-android.sh)
    for name in "${scripts[@]}"; do
        stamp="$HOME/.config/sb-dev-tools/$name.sha256"
        if [ "$name" = "dev-tools-android.sh" ] && [ "$ARCH" != "x86_64" ]; then
            fail "$name can't run on this VM's $ARCH CPU (Google makes no Android tools for ARM-based Linux); as sb-admin set ANDROID=false in $TOOLS_CONF"
        elif [ ! -f "$stamp" ]; then
            fail "$name hasn't finished yet (sb-agent's first-run setup runs it at desktop login; log: ~/sb-firstrun.log)"
        elif [ "$(cat "$stamp")" != "$(sha256 "$LIB_DIR/$name")" ]; then
            warn "$name changed since its last run; log out and in to apply it"
        else
            pass "$name finished"
        fi
    done
}

# check_cli SETTING NAME COMMAND: COMMAND --version works in a new shell if SETTING is true
check_cli() {
    local version
    if [ "${!1:-false}" != "true" ]; then
        skip "$2 is off ($1=false or no $TOOLS_CONF)"
        return
    fi
    version="$(in_shell "$3 --version" | head -1)"
    if [ -n "$version" ]; then
        pass "$2: $version"
    else
        fail "$3 not found in a new shell (as sb-agent: $LIB_DIR/dev-tools-${1,,}.sh)"
    fi
}

check_jetbrains() {
    local toolbox="$HOME/.local/share/JetBrains/toolbox-setup/bin/jetbrains-toolbox" ides
    if [ "$JETBRAINS" != "true" ]; then
        skip "JetBrains Toolbox is off (JETBRAINS=false or no $TOOLS_CONF)"
    elif [ ! -x "$toolbox" ]; then
        fail "JetBrains Toolbox not installed (as sb-agent: $LIB_DIR/dev-tools-jetbrains.sh)"
    elif [ ! -f "$HOME/.local/share/applications/jetbrains-toolbox.desktop" ]; then
        warn "JetBrains Toolbox downloaded but never started; run $toolbox"
    else
        ides="$(find "$HOME/.local/share/JetBrains/Toolbox/apps" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort | paste -sd' ')"
        if [ -n "$ides" ]; then
            pass "JetBrains Toolbox set up; IDEs installed: $ides"
        else
            warn "JetBrains Toolbox set up but no IDEs installed yet; install WebStorm from its window"
        fi
    fi
}

check_dev_tools() {
    local bwrap node
    section "Developer tools (sb-agent)"
    check_stamps
    check_cli CLAUDE "Claude Code" claude
    check_cli CODEX "Codex CLI" codex
    check_cli GROK "Grok Build" grok
    if [ "$CLAUDE" = "true" ] || [ "$CODEX" = "true" ] || [ "$GROK" = "true" ]; then
        # The agents' sandboxes run bubblewrap from PATH; only Ubuntu's may create user namespaces
        bwrap="$(in_shell 'command -v bwrap')"
        if [ "$bwrap" = "/usr/bin/bwrap" ]; then
            pass "the agents' sandboxes find /usr/bin/bwrap"
        else
            fail "bwrap in a new shell is '${bwrap:-missing}', not /usr/bin/bwrap (sandboxes need it)"
        fi
    fi
    node="$(in_shell 'node --version')"
    if [ -n "$node" ] && in_shell 'npm --version' >/dev/null; then
        pass "Node.js $node and npm (nvm)"
    else
        fail "node/npm not found in a new shell (nvm; as sb-agent: $LIB_DIR/dev-tools-user.sh)"
    fi
    check_jetbrains
}

# --------------------------------------------------------------------------------------------------
check_containers_agent() {
    local rootless output ping session desktop
    section "Containers (sb-agent)"
    rootless="$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)"
    if [ "$rootless" = "true" ]; then pass "podman runs rootless"; else fail "podman info failed or isn't rootless"; fi
    # Output first, then grep: grep -q stopping early could fail the pipe (pipefail)
    output="$(podman run --rm quay.io/podman/hello 2>/dev/null)"
    if grep -q "Hello Podman World" <<< "$output"; then
        pass "podman run works (pulled and ran quay.io/podman/hello)"
    else
        fail "podman run quay.io/podman/hello failed"
    fi
    output="$(docker run --rm quay.io/podman/hello 2>/dev/null)"
    if grep -q "Hello Podman World" <<< "$output"; then
        pass "docker run works (through podman)"
    else
        fail "docker run quay.io/podman/hello failed"
    fi
    podman rmi -f quay.io/podman/hello >/dev/null 2>&1
    # shellcheck disable=SC2016  # expanded by the new shell, where ~/.bashrc sets DOCKER_HOST
    ping="$(in_shell 'curl -s --max-time 5 --unix-socket "${DOCKER_HOST#unix://}" http://d/_ping')"
    if [ "$ping" = "OK" ]; then
        pass "Docker API socket answers at \$DOCKER_HOST"
    else
        fail "Docker API socket doesn't answer (systemctl --user status podman.socket; DOCKER_HOST in ~/.bashrc)"
    fi
    # Apps started from the menu (IDE Docker plugins, Testcontainers) get the desktop session's
    # environment, which podman-docker's /etc/profile.d/podman-docker.sh gives DOCKER_HOST; ~/.bashrc
    # doesn't reach them. Read from the running session itself.
    session="$(pgrep -u "$ME" -x xfce4-session 2>/dev/null | head -n 1)" || true
    if [ -z "$session" ]; then
        skip "DOCKER_HOST for apps started from the menu: $ME's desktop isn't running"
    else
        desktop="$(tr '\0' '\n' <"/proc/$session/environ" 2>/dev/null | sed -n 's/^DOCKER_HOST=//p')" || true
        if [ "$desktop" = "unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock" ]; then
            pass "apps started from the menu get DOCKER_HOST, Podman's socket (from /etc/profile.d/podman-docker.sh)"
        else
            fail "$ME's desktop session has DOCKER_HOST '${desktop:-unset}', so IDEs started from the menu can't reach Podman (is podman-docker installed? as sb-admin: sudo $LIB_DIR/dev-tools-system.sh)"
        fi
    fi
}

# --------------------------------------------------------------------------------------------------
# boot_emulator AVD SHELL_PATH: boots AVD headless, read-only on a port of its own, so it changes
# nothing and doesn't clash with running emulators
boot_emulator() {
    local avd="$1" shell_path="$2" port=5584 serial log pid version="" start elapsed exited=false
    serial="emulator-$port"
    echo "        booting $avd headless (up to 10 minutes)..."
    log="$HOME/.cache/sb-verify-emulator-$avd.log"
    mkdir -p "$(dirname "$log")"
    PATH="$shell_path" nohup emulator -avd "$avd" -port "$port" -read-only -no-window -no-audio \
        -no-snapshot -no-boot-anim -gpu software >"$log" 2>&1 &
    pid=$!
    # Poll until it has booted, exits on its own or 10 minutes pass
    start=$SECONDS
    while [ $((SECONDS - start)) -lt 600 ] && kill -0 "$pid" 2>/dev/null; do
        if [ "$(PATH="$shell_path" timeout 10 adb -s "$serial" shell getprop sys.boot_completed \
            2>/dev/null | tr -d '\r')" = "1" ]; then
            version="$(PATH="$shell_path" timeout 10 adb -s "$serial" shell getprop \
                ro.build.version.release 2>/dev/null | tr -d '\r')"
            break
        fi
        sleep 5
    done
    elapsed=$((SECONDS - start))
    kill -0 "$pid" 2>/dev/null || exited=true
    PATH="$shell_path" timeout 10 adb -s "$serial" emu kill >/dev/null 2>&1
    # Give it 30 seconds to shut down, then stop it
    for _ in $(seq 30); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    kill -9 "$pid" 2>/dev/null
    if [ -n "$version" ]; then
        pass "emulator '$avd' booted in ${elapsed}s (Android $version)"
        rm -f "$log"
    else
        if [ "$exited" = "true" ]; then
            fail "emulator '$avd' exited after ${elapsed}s without booting; log: $log"
        else
            fail "emulator '$avd' didn't finish booting within 10 minutes; log: $log"
        fi
        tail -n 5 "$log" | sed 's/^/        /'
    fi
}

check_emulators() {
    local avds avd shell_path
    if [ ! -e "$KVM_DEVICE" ]; then
        if [ "$HOST_PLATFORM" = "mac" ]; then
            skip "emulators: UTM can't give the VM KVM, so dev-tools-android.sh installed none; run apps on the Mac with its own adb, once you've fetched, scanned and reviewed the code (docs/android.md)"
        else
            fail "emulators: no $KVM_DEVICE, so dev-tools-android.sh installed none (see the KVM checks above; after fixing, run it again)"
        fi
        return
    fi
    if grep -qi "is installed and usable" <<< "$(in_shell 'emulator -accel-check')"; then
        pass "emulator can use KVM"
    else
        fail "emulator -accel-check: KVM not usable"
    fi
    avds="$(in_shell 'avdmanager list avd -c' | tr '\n' ' ')"
    for avd in pixel8 wear; do
        if [[ " $avds " == *" $avd "* ]]; then
            pass "emulator '$avd' exists"
        else
            fail "emulator '$avd' missing (as sb-agent: $LIB_DIR/dev-tools-android.sh, which adds the missing ones)"
        fi
    done
    if [ "$BOOT_EMULATORS" != "true" ]; then
        skip "emulator boot test, a few minutes each (from the host: ./setup.sh --verify ${VM_NAME:-NAME} --emulators; in the VM, as sb-agent: verify-vm --emulators)"
        return
    fi
    # shellcheck disable=SC2016  # expanded by the new shell
    shell_path="$(in_shell 'echo "$PATH"')"
    PATH="$shell_path" adb start-server >/dev/null 2>&1
    for avd in wear pixel8; do
        if [[ " $avds " == *" $avd "* ]]; then
            boot_emulator "$avd" "$shell_path"
        fi
    done
}

check_android() {
    local java version
    section "Android (sb-agent)"
    if [ "$ANDROID" != "true" ]; then
        skip "Android tools are off (ANDROID=false or no $TOOLS_CONF)"
        return
    fi
    if [ "$ARCH" != "x86_64" ]; then
        skip "Android tools: Google makes none for $ARCH Linux"
        return
    fi
    java="$(in_shell 'java -version 2>&1 | head -1')"
    if [[ "$java" == *'"21.'* ]]; then
        pass "Java: $java"
    else
        fail "Java 21 not found in a new shell (got: ${java:-nothing}; as sb-agent: $LIB_DIR/dev-tools-android.sh)"
    fi
    # shellcheck disable=SC2016  # expanded by the new shell
    if [[ "$(in_shell 'echo $JAVA_HOME')" == "$HOME/.sdkman/candidates/java/"* ]]; then
        pass "JAVA_HOME points at SDKMAN's Java"
    else
        fail "JAVA_HOME isn't set to SDKMAN's Java (as sb-agent: $LIB_DIR/dev-tools-android.sh, which sets it in ~/.bashrc)"
    fi
    version="$(in_shell 'adb version' | head -1)"
    if [ -n "$version" ]; then
        pass "platform-tools: $version"
    else
        fail "adb not found in a new shell (platform-tools; as sb-agent: $LIB_DIR/dev-tools-android.sh)"
    fi
    if [ -x "$HOME/.local/share/android-studio/bin/studio" ]; then
        pass "Android Studio installed"
    else
        fail "Android Studio not installed (as sb-agent: $LIB_DIR/dev-tools-android.sh)"
    fi
    check_emulators
}

# --------------------------------------------------------------------------------------------------
summary_line() {
    local network clipboard sound
    case "$NETWORK_MODE" in
        nat) network="NAT network" ;;
        bridged) network="bridged network" ;;
        *) network="network mode unknown" ;;
    esac
    case "$CLIPBOARD" in
        true) clipboard="clipboard shared" ;;
        false) clipboard="no clipboard sharing" ;;
        *) clipboard="clipboard unknown" ;;
    esac
    case "$SOUND" in
        true) sound="sound on" ;;
        false) sound="no sound" ;;
        *) sound="sound unknown" ;;
    esac
    echo "VM ${VM_NAME:-$(hostname)}${UBUNTU_RELEASE:+ (Ubuntu $UBUNTU_RELEASE)}: $ARCH on $(host_name), $network, $clipboard, $sound"
}

echo "${BOLD}Sandbox VM checks${RESET} as $ME on $(hostname), $(date '+%Y-%m-%d %H:%M')"
summary_line
check_install
check_accounts
check_hardware
check_display
check_kvm
check_network
check_firewall
check_llm_proxy
check_containers_system
check_sandboxes
check_firstrun
check_ai_apps
if [ "$ME" != "sb-agent" ]; then
    section "Developer tools"
    skip "developer tools checks run as sb-agent"
else
    check_dev_tools
    check_containers_agent
    check_android
    check_clipman
fi

printf '\n%s%d passed, %d failed, %d warnings%s\n' "$BOLD" "$PASSED" "$FAILED" "$WARNED" "$RESET"
if [ "$ME" = "sb-agent" ]; then
    echo "Still to check by hand: the desktop resizes with the window$( [ "$CLAUDE" = "true" ] && \
        echo ", and Claude Code with /sandbox on")."
fi
[ "$FAILED" -eq 0 ]
