#!/bin/bash
# Turning off sb-agent-net-detect.timer by hand lasts: allow, block, remove and apply all run
# ensure_installed, which must leave the timer alone, and only install turns it on, at once when
# systemd is running (in the installer's chroot it can only enable it). If it can't turn the timer
# on, install still turns off printing, mDNS and PackageKit, then fails. A symlink in place of a unit
# file (a masked unit's link to /dev/null) is left alone. docs/firewall.md lists every file
# ensure_installed writes.
#
# Sources the real agent-net and runs its real ensure_installed and install_main. Every file they
# write is under a temp folder (SB_AGENT_NET_TEST_ROOT). systemctl is a function that only logs, and
# a folder of stand-ins that log and refuse comes first on PATH, in case anything reaches past it.

# agent-net, which ShellCheck doesn't follow here, reads these variables and calls these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/needs-vm-bash.sh
. "$REPO_DIR/tests/needs-vm-bash.sh"
mkdir -p "$T/root" "$T/bin"
for tool in systemctl pkexec sudo nmcli iptables ip6tables iptables-restore ip6tables-restore; do
    printf '#!/bin/sh\necho "%s $*" >>"%s/reached"\nexit 1\n' "$tool" "$T" >"$T/bin/$tool"
    chmod +x "$T/bin/$tool"
done
export PATH="$T/bin:$PATH"
SB_AGENT_NET_TEST_ROOT="$T/root"
# shellcheck source=/dev/null
. "$REPO_DIR/vm/agent-net"
# agent-net sets these, and this test checks failures itself
set +e +o pipefail

# systemctl: logs every call; is-enabled answers disabled for the timer, enabled otherwise. Enabling
# the timer ends with TIMER_ENABLE_RC.
TIMER_ENABLE_RC=0
systemctl() {
    echo "systemctl $*" >>"$T/calls"
    case "$*" in
      is-enabled*"$DETECT_TIMER"*) echo disabled; false ;;
      "is-enabled --quiet"*) true ;;
      is-enabled*) echo enabled ;;
      enable*"$DETECT_TIMER"*) return "$TIMER_ENABLE_RC" ;;
      *) true ;;
    esac
}
require_root() { :; }
turn_off_deputies() { echo "turn_off_deputies" >>"$T/calls"; }
read_config() { :; }
read_detected() { :; }

# --- allow, block, remove and apply leave a timer that's off alone ---
: >"$T/calls"
ensure_installed >/dev/null 2>&1 || bad "ensure_installed failed"
grep -F "$DETECT_TIMER" "$T/calls" | grep -qv '^systemctl is-enabled' &&
    bad "ensure_installed changed the timer: $(grep -F "$DETECT_TIMER" "$T/calls")"
[ -f "$T/root/etc/systemd/system/$DETECT_TIMER" ] || bad "ensure_installed didn't write the timer's unit"
# docs/firewall.md's "Files and logs" is the one list of the files it writes, so it must have each
listed="$(sed -n '/^## Files and logs$/,/^## /p' "$REPO_DIR/docs/firewall.md")"
while IFS= read -r file; do
    file="${file#"$T/root"}"
    case "$listed" in
      *"| \`$file\` |"*|*"| \`$file\`, "*|*"| \`${file%.timer}.service\`, \`.timer\` |"*) ;;
      *) bad "ensure_installed writes $file, which docs/firewall.md's Files and logs doesn't list" ;;
    esac
done < <(find "$T/root" -type f)
# Each of them gets there through ensure_installed, and nothing else in agent-net enables the timer
[ "$(grep -cE '^[[:space:]]+enable_detect_timer([[:space:]]|$)' "$REPO_DIR/vm/agent-net")" -eq 1 ] ||
    bad "enable_detect_timer should be called once, by install"

# --- install turns it on: at once with systemd running, enabled only in a chroot ---
: >"$T/calls"
mkdir -p "$T/root/run/systemd/system"
strict "$T/out" install_main; RC=$?; [ "$RC" -eq 0 ] || bad "install failed with systemd running: $(head -n 3 "$T/out")"
grep -qx "systemctl enable --quiet --now $DETECT_TIMER" "$T/calls" ||
    bad "install didn't start the timer: $(grep -F "$DETECT_TIMER" "$T/calls")"
: >"$T/calls"
rmdir "$T/root/run/systemd/system"
strict "$T/out" install_main; RC=$?; [ "$RC" -eq 0 ] || bad "install failed in a chroot: $(head -n 3 "$T/out")"
grep -qx "systemctl enable --quiet $DETECT_TIMER" "$T/calls" ||
    bad "install in a chroot didn't enable the timer: $(grep -F "$DETECT_TIMER" "$T/calls")"

# --- if it can't turn the timer on, install still turns off the others, then fails ---
: >"$T/calls"
TIMER_ENABLE_RC=1
strict "$T/out" install_main; rc=$?; out="$(cat "$T/out")"
[ "$rc" -ne 0 ] || bad "install succeeded, though the timer couldn't be turned on: $out"
grep -qx turn_off_deputies "$T/calls" || bad "install didn't turn off $DEPUTY_NAMES when the timer failed: $out"
TIMER_ENABLE_RC=0

# --- a symlink is left alone, and so is its target (a masked unit's link goes to /dev/null) ---
unit="$T/root/etc/systemd/system/$DETECT_TIMER"
for held in "other text" "$(detect_timer_unit)"; do
    printf '%s\n' "$held" >"$T/target"
    chmod 600 "$T/target"
    rm -f "$unit"
    ln -s "$T/target" "$unit"
    out="$(ensure_installed 2>&1)" || bad "ensure_installed failed with the timer's unit a symlink: $out"
    [ -L "$unit" ] || bad "ensure_installed replaced the symlink"
    [ "$(cat "$T/target")" = "$held" ] || bad "ensure_installed wrote through the symlink"
    [ -n "$(find "$T/target" -perm 600)" ] || bad "ensure_installed changed the mode of the symlink's target"
    grep -qF "Warning: /etc/systemd/system/$DETECT_TIMER is a symlink" <<<"$out" ||
        bad "ensure_installed didn't warn about the symlink: $out"
done
rm -f "$unit"

[ ! -e "$T/reached" ] || bad "a real command was reached: $(cat "$T/reached")"
[ "$FAILED" -eq 0 ] && echo "detect timer: ok"
exit "$FAILED"
