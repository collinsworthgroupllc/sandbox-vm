#!/bin/bash
# verify-vm's account checks, fed good and bad states: that SSH takes keys only and forwards no SSH
# agent, X display or Unix socket, from sshd -T as root (with the Match blocks for sb-agent logging
# in from the VM itself) or from the files without root; that the temporary password was changed;
# and that sb-agent has no group that leads to root, su's PAM file is checked, and polkit's rule is
# there.
#
# verify-vm belongs in the VM, so this copies out only these functions and runs them with stand-ins
# for sudo, sshd, systemctl, passwd, id and getent. The SSH files and the polkit rule are read from a
# temp folder in place of /etc/ssh and /etc/polkit-1.

# The copied-out functions, which ShellCheck doesn't follow, call these and read these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# check_ssh lowercases with ${VAR,,}
. "$REPO_DIR/tests/needs-vm-bash.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"

for name in in_list sshd_settings check_ssh check_password check_groups; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$VERIFY")"
    if [ -z "$fn" ]; then
        bad "verify-vm has no $name"
    else
        # Only defines the function, reading the SSH files and the polkit rule from $T
        fn="${fn//\/etc\/ssh/$T/ssh}"
        eval "${fn//\/etc\/polkit-1/$T/polkit-1}"
    fi
done
for name in PRIVILEGED_GROUPS SU_PROGRAMS; do
    line="$(grep "^$name=(.*)\$" "$VERIFY")"
    if [ -z "$line" ]; then
        bad "verify-vm has no $name"
    else
        eval "$line"
    fi
done
if [ "$FAILED" -ne 0 ]; then
    exit 1
fi

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; }
warn() { echo "WARN: $1"; }
skip() { echo "SKIP: $1"; }
systemctl() { echo active; }

# says WANT TEXT GOT: GOT must have a line that starts with WANT (PASS, FAIL, WARN or SKIP) and
# contains TEXT
says() {
    local want="$1" text="$2" got="$3"
    grep -- "^$want: " <<< "$got" | grep -qF -- "$text" ||
        bad "wanted $want with \"$text\", got: ${got:-nothing}"
}

# --- SSH ---
mkdir -p "$T/ssh/sshd_config.d" "$T/home/.ssh"
HOME="$T/home"
echo "ssh-ed25519 AAAA host" >"$HOME/.ssh/authorized_keys"
SSHD_DROP_IN="$T/ssh/sshd_config.d/10-sandbox.conf"
SANDBOX_CONF='PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowAgentForwarding no
X11Forwarding no
AllowStreamLocalForwarding no'
printf '%s\n' "$SANDBOX_CONF" >"$SSHD_DROP_IN"
printf 'Include %s/ssh/sshd_config.d/*.conf\nX11Forwarding yes\n' "$T" >"$T/ssh/sshd_config"

# sudo stands in for root: SUDO_OK says if sudo works, sshd -T prints SSHD_T and exits with
# SSHD_T_RC, and the polkit rule reads as RULE_TEXT. Each call is logged.
SUDO_OK=true SSHD_T="" SSHD_T_RC=0 RULE_TEXT=""
sudo() {
    printf 'sudo %s\n' "$*" >>"$T/calls"
    [ "$SUDO_OK" = true ] || return 1
    case "$*" in
        "-n true") ;;
        "-n sshd -T -C user=sb-agent,host=localhost,addr=127.0.0.1")
            printf '%s\n' "$SSHD_T"
            return "$SSHD_T_RC" ;;
        "-n cat $T/polkit-1/rules.d/10-sb-agent-no-admin.rules") printf '%s\n' "$RULE_TEXT" ;;
        *) unexpected "sudo $*" ;;
    esac
}
# What sshd -T prints for these settings, with WHAT changed (e.g. passwordauthentication yes)
sshd_t() {
    printf 'port 22\n%s\n' "${SANDBOX_CONF,,}" | awk -v k="${1%% *}" -v v="${1#* }" '$1 == k { $2 = v } { print }'
}

# Without root, the files are read, and the message says Match blocks weren't checked
: >"$T/calls"
ME=sb-agent
out="$(check_ssh)"
says PASS "takes keys only" "$out"
says PASS "Match blocks weren't checked: that takes root (sb-admin's run, after sudo -v)" "$out"
says PASS "forwards no SSH agent" "$out"
[ ! -s "$T/calls" ] || bad "sb-agent's run called sudo"
ME=sb-admin SUDO_OK=false
says PASS "Match blocks weren't checked: that takes root (run sudo -v, then this again)" "$(check_ssh)"
SUDO_OK=true SSHD_T_RC=1
says PASS "Match blocks weren't checked: sudo sshd -T failed" "$(check_ssh)"
SSHD_T_RC=0

# A drop-in that leaves passwords and X11 to sshd_config fails
ME=sb-agent
printf 'PermitRootLogin no\n' >"$SSHD_DROP_IN"
out="$(check_ssh)"
says FAIL "isn't key-only: PasswordAuthentication=default KbdInteractiveAuthentication=default" "$out"
says FAIL "X11Forwarding=yes" "$out"
rm "$SSHD_DROP_IN"
says FAIL "no $SSHD_DROP_IN" "$(check_ssh)"
printf '%s\n' "$SANDBOX_CONF" >"$SSHD_DROP_IN"

# A later drop-in's Match block allows passwords. Only sshd -T, as root, sees it.
printf 'Match all\n    PasswordAuthentication yes\n    PermitRootLogin yes\n' >"$T/ssh/sshd_config.d/20-x.conf"
ME=sb-admin SUDO_OK=true
SSHD_T="$(sshd_t "passwordauthentication yes" | sed 's/^permitrootlogin no$/permitrootlogin yes/')"
: >"$T/calls"
out="$(check_ssh)"
says FAIL "isn't key-only: PasswordAuthentication=yes PermitRootLogin=yes" "$out"
grep -qx 'sudo -n sshd -T -C user=sb-agent,host=localhost,addr=127.0.0.1' "$T/calls" ||
    bad "check_ssh didn't ask sshd -T, as root, about a login as sb-agent"
SSHD_T="$(sshd_t "allowagentforwarding yes")"
says FAIL "AllowAgentForwarding=yes" "$(check_ssh)"
SSHD_T="$(sshd_t "port 22")"
out="$(check_ssh)"
says PASS "takes keys only: no passwords, no root logins (sshd -T for sb-agent from 127.0.0.1, with the Match blocks for that login)" "$out"
says PASS "forwards no SSH agent, X11 or Unix sockets into the VM (sshd -T" "$out"
rm "$T/ssh/sshd_config.d/20-x.conf"

# A file that can't be read is only a warning, unless the files before it set all six
ME=sb-agent
CLOUD="$T/ssh/sshd_config.d/50-cloud-init.conf"
echo "PasswordAuthentication yes" >"$CLOUD"
chmod 000 "$CLOUD"
says PASS "takes keys only" "$(check_ssh)"
grep -v AllowStreamLocal <<< "$SANDBOX_CONF" >"$SSHD_DROP_IN"
if [ ! -r "$CLOUD" ]; then
    says WARN "can't be read to be sure: $CLOUD" "$(check_ssh)"
fi
rm -f "$CLOUD"
printf '%s\n' "$SANDBOX_CONF" >"$SSHD_DROP_IN"

# The host's keys
: >"$HOME/.ssh/authorized_keys"
says FAIL "no SSH keys in sb-agent's" "$(check_ssh)"

# --- The temporary password ---
# passwd -S prints the account's password status: its third field is the last change, which
# chage -d 0 sets to day 0
passwd() {
    [ "$*" = "-S $ME" ] || unexpected "passwd $*"
    printf '%s\n' "$PASSWD_S"
}
ME=sb-agent
PASSWD_S="sb-agent P 2026-11-07 0 99999 7 -1"
says PASS "sb-agent has set their own password" "$(check_password)"
PASSWD_S="sb-agent P 1970-01-01 0 99999 7 -1"
says FAIL "still has the temporary password" "$(check_password)"
PASSWD_S="sb-agent P 01/01/1970 0 99999 7 -1"
says FAIL "still has the temporary password" "$(check_password)"
PASSWD_S=""
says WARN "couldn't read sb-agent's password status" "$(check_password)"
ME=root
[ -z "$(check_password)" ] || bad "check_password checked root's password"

# --- Groups, su and polkit ---
# id -nG prints ADMIN_GROUPS and AGENT_GROUPS; getent group kvm succeeds if KVM is true, and the
# sb-agent group's members are AGENT_MEMBERS. check_su has its own test (tests/test-su-lock.sh).
id() {
    case "$*" in
        "-nG sb-admin") echo "$ADMIN_GROUPS" ;;
        "-nG sb-agent") echo "$AGENT_GROUPS" ;;
        *) unexpected "id $*" ;;
    esac
}
getent() {
    case "$*" in
        "group kvm") [ "$KVM" = true ] && echo "kvm:x:993:sb-agent" ;;
        "group sb-agent") echo "sb-agent:x:1001:$AGENT_MEMBERS" ;;
        passwd) printf '%s\n' "sb-admin:x:1000:1000::/home/sb-admin:/bin/bash" \
                    "sb-agent:x:1001:1001::/home/sb-agent:/bin/bash" ${AGENT_PRIMARY:+"$AGENT_PRIMARY"} ;;
        *) unexpected "getent $*" ;;
    esac
}
check_su() { printf '%s\n' "$*" >"$T/su"; }
# check_su_pam has its own test (tests/test-su-lock.sh), and in sb-agent's run it tries each snap's
# su, which would be this computer's: a stand-in records the file it was given
check_su_pam() { printf '%s\n' "$*" >"$T/su-pam"; }
RULE_DIR="$T/polkit-1/rules.d"
mkdir -p "$RULE_DIR"
# The rule system-setup.sh writes, so the check and the rule stay in step
RULE_TEXT="$(sed -n '/^cat > \/etc\/polkit-1\/rules.d\/10-sb-agent-no-admin.rules <</,/^EOF$/p' \
    "$REPO_DIR/vm/system-setup.sh" | sed '1d;$d')"
[ -n "$RULE_TEXT" ] || bad "couldn't find the polkit rule in vm/system-setup.sh"
printf '%s\n' "$RULE_TEXT" >"$RULE_DIR/10-sb-agent-no-admin.rules"
good_groups() { ADMIN_GROUPS="sb-admin sudo" AGENT_GROUPS="sb-agent kvm" AGENT_MEMBERS="" AGENT_PRIMARY="" KVM=true; }
good_groups
ME=sb-agent
out="$(check_groups)"
says PASS "sb-admin can use sudo" "$out"
says PASS "sb-agent has no sudo or admin groups (its groups: sb-agent kvm)" "$out"
says PASS "sb-agent is in the kvm group" "$out"
says PASS "no other account is in the sb-agent group" "$out"
says PASS "polkit never accepts an administrator's password from sb-agent or its containers" "$out"
if grep -q '^FAIL' <<< "$out"; then bad "a good state failed: $out"; fi
[ "$(cat "$T/su")" = "${SU_PROGRAMS[*]}" ] || bad "check_groups didn't check the su programs"
[ "$(cat "$T/su-pam")" = /etc/pam.d/su ] || bad "check_groups didn't check /etc/pam.d/su"

ADMIN_GROUPS="sb-admin"
says FAIL "sb-admin isn't in the sudo group" "$(check_groups)"
good_groups
for group in "${PRIVILEGED_GROUPS[@]}"; do
    AGENT_GROUPS="sb-agent kvm $group"
    says FAIL "sb-agent is in: $group, which can lead to root" "$(check_groups)"
done
AGENT_GROUPS="sb-agent sudo kvm docker"
says FAIL "sb-agent is in: sudo docker," "$(check_groups)"
# A group whose name only contains a privileged one's is fine
AGENT_GROUPS="sb-agent kvm sudoers-x mydocker"
says PASS "sb-agent has no sudo or admin groups" "$(check_groups)"
AGENT_GROUPS="sb-agent"
says FAIL "sb-agent isn't in the kvm group" "$(check_groups)"
KVM=false
if grep -q 'kvm group' <<< "$(check_groups)"; then bad "the kvm group was checked on a VM without one"; fi
good_groups
AGENT_MEMBERS="sb-agent,sb-admin"
says FAIL "the sb-agent group has other accounts in it, or as their own group: sb-agent,sb-admin" "$(check_groups)"
AGENT_MEMBERS="sb-agent"
says PASS "no other account is in the sb-agent group" "$(check_groups)"
# An account whose own group is sb-agent's isn't in its member list, but opens the same folders
AGENT_PRIMARY="intruder:x:1005:1001::/home/intruder:/bin/sh"
says FAIL "or as their own group: sb-agent,intruder" "$(check_groups)"
AGENT_PRIMARY=""
good_groups

# The polkit rule: read directly when its folder opens, as sb-admin with sudo when it doesn't
printf '' >"$RULE_DIR/10-sb-agent-no-admin.rules"
says FAIL "10-sb-agent-no-admin.rules is missing" "$(check_groups)"
# The old rule, on the name: a rootless container's UID has none, so it got sb-admin's prompt
printf '%s\n' 'polkit.addAdminRule(function(action, subject) {' \
    '    if (subject.user === "sb-agent") { return ["unix-user:root"]; }' \
    '    return null;' '});' >"$RULE_DIR/10-sb-agent-no-admin.rules"
says FAIL "10-sb-agent-no-admin.rules isn't the rule system-setup.sh writes now" "$(check_groups)"
# The admin rule alone, without the one that refuses udisks: the active desktop session could mount
# a disk image of its own
sed '/^\/\/ Nor can anyone else use udisks/,$d' <<<"$RULE_TEXT" >"$RULE_DIR/10-sb-agent-no-admin.rules"
grep -q udisks2 "$RULE_DIR/10-sb-agent-no-admin.rules" && bad "the test's rule without udisks still has it"
out="$(check_groups)"
says FAIL "10-sb-agent-no-admin.rules lacks the udisks rule" "$out"
case "$out" in *"sb-admin's password"*) bad "a missing udisks rule blamed the admin rule: $out" ;; esac
rm -r "$T/polkit-1"
: >"$T/calls"
ME=sb-agent
says SKIP "the polkit rule (needs root: checked as sb-admin, with sudo)" "$(check_groups)"
[ ! -s "$T/calls" ] || bad "sb-agent's run called sudo"
ME=sb-admin SUDO_OK=false
says SKIP "the polkit rule (needs root: run sudo -v, then this again)" "$(check_groups)"
SUDO_OK=true
says PASS "polkit never accepts" "$(check_groups)"
RULE_TEXT=""
says FAIL "10-sb-agent-no-admin.rules is missing" "$(check_groups)"

no_unexpected
[ "$FAILED" -eq 0 ] && echo "verify-vm accounts: ok"
exit "$FAILED"
