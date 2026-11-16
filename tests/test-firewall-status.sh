#!/bin/bash
# Tests what agent-net status and the login notice say about sb-agent's firewall (report_state in
# vm/agent-net), for each state of its service and rules, that its boot service has no time limit,
# and how it finds and turns off DEPUTY_UNITS. Sources the real agent-net, with systemctl,
# iptables, the root check and what install writes stubbed.

# agent-net, which ShellCheck doesn't follow here, reads these variables and calls these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/needs-vm-bash.sh
. "$REPO_DIR/tests/needs-vm-bash.sh"

SB_AGENT_NET_TEST_ROOT="$T"
# shellcheck source=/dev/null
. "$REPO_DIR/vm/agent-net"
# agent-net sets these, and this test checks failures itself
set +e +o pipefail
# IPv6 is on, whatever this machine has: rules_loaded and agent-net loaded look for this file
mkdir -p "$T/proc/net"
: >"$T/proc/net/if_inet6"

# The stubs. SERVICE_STATE is what systemctl says; RULES is yes (loaded), no, broken (iptables itself
# fails) or unknown (not root, so it can't look). DEPUTY_STATE is what systemctl says of
# DEPUTY_UNITS, DEPUTY_RUNNING the one still running, and MASK_RC and STOP_RC how turning them off
# ends. The detect timer is disabled, as at the first install.
SERVICE_STATE=active
RULES=yes
DEPUTY_STATE=masked
DEPUTY_RUNNING=""
MASK_RC=0
STOP_RC=0
systemctl() {
    case "$1" in
      is-active)
        if [ "$2" = --quiet ]; then [ "$3" = "$DEPUTY_RUNNING" ]; else echo "$SERVICE_STATE"; fi ;;
      is-enabled) if [ "$2" = "$DETECT_TIMER" ]; then echo disabled; else echo "$DEPUTY_STATE"; fi ;;
      mask) return "$MASK_RC" ;;
      stop) return "$STOP_RC" ;;
    esac
}
# The three chains as agent-net loads them, for -S CHAIN. EMPTIED names one that's been emptied
# (iptables -F), and EXTRA_RANGE is a UID range of sb-agent's the chains don't send to the rules.
EMPTIED="" EXTRA_RANGE=""
chain_rules() {
    if [ "$1" = "$EMPTIED" ]; then
        echo "-N $1"
        return
    fi
    case "$1" in
      "$OUT_CHAIN") printf '%s\n' "-N $1" "-A $1 -m owner --uid-owner 1001 -j $RULES_CHAIN" \
                        "-A $1 -m owner --uid-owner 165536-231071 -j $RULES_CHAIN" ;;
      "$RULES_CHAIN") printf '%s\n' "-N $1" "-A $1 -o lo -j RETURN" "-A $1 -d 10.0.0.0/8 -j $REJECT_CHAIN" ;;
      "$REJECT_CHAIN") printf '%s\n' "-N $1" "-A $1 -j REJECT --reject-with icmp-admin-prohibited" ;;
    esac
}
agent_uids() { AGENT_UIDS=(1001 165536-231071 ${EXTRA_RANGE:+"$EXTRA_RANGE"}); }
iptables() {
    case "$*" in *" -S sb-agent-"*) [ "$RULES" = yes ] && chain_rules "${!#}"; return ;; esac
    case "$RULES" in
      yes) printf '%s\n' "-P OUTPUT ACCEPT" "-A OUTPUT -j $OUT_CHAIN" ;;
      no) echo "-P OUTPUT ACCEPT" ;;
      *) return 1 ;;
    esac
}
# What -S OUTPUT prints for IPv6, and the two chains' listings for -L
RULES6=first
ip6tables() {
    case "$*" in *" -L "*) printf 'Chain\n pkts bytes target\n   4 240 REJECT all\n' ; return ;; esac
    case "$*" in *" -S sb-agent-"*) chain_rules "${!#}"; return ;; esac
    case "$RULES6" in
      first) echo "-A OUTPUT -j $OUT_CHAIN" ;;
      missing) echo "-P OUTPUT ACCEPT" ;;
      behind) printf '%s\n' "-A OUTPUT -j ufw-before-output" "-A OUTPUT -j $OUT_CHAIN" ;;
    esac
}
is_root() { [ "$RULES" != unknown ]; }

RULES_READ=true
NETWORKS=(10.0.0.0/8)
ALLOW_NETS=(); ALLOWS=(); BLOCKS=()

# --- In force means the chains do their job, not only that OUTPUT jumps to them ---
RULES=yes RULES6=first
if rules_loaded; then echo "pass: the full chains are in force"; else bad "the full chains aren't in force"; fi
for EMPTIED in sb-agent-out sb-agent-rules sb-agent-reject; do
    if rules_loaded; then
        bad "an emptied $EMPTIED counts as in force"
    else
        echo "pass: an emptied $EMPTIED isn't in force"
    fi
done
EMPTIED="" EXTRA_RANGE=300000-365535
if rules_loaded; then
    bad "a UID range the chains don't send to the rules counts as in force"
else
    echo "pass: every one of sb-agent's UID ranges has to go through the rules"
fi
EXTRA_RANGE=""
# says SERVICE RULES TEXT [NOT_TEXT]: report_state must say TEXT, and not NOT_TEXT
says() {
    local out
    SERVICE_STATE="$1"; RULES="$2"
    REPORT=()
    report_state
    out="${REPORT[*]}"
    case "$out" in
      *"$3"*)
        case "$out" in
          *"${4:-(nothing to rule out)}"*) ;;
          *) echo "pass: service $1, rules $2"; return 0 ;;
        esac ;;
    esac
    bad "service $1, rules $2: $out"
}

# Every message about the boot fallback says what it blocks in the same words, FALLBACK_BLOCKED,
# and they name the ports too: apply --boot keeps the port blocks
case "$FALLBACK_BLOCKED" in
  "every private network, and the networks and ports blocked in"*) ;;
  *) bad "FALLBACK_BLOCKED doesn't name every private network and the blocked networks and ports: $FALLBACK_BLOCKED" ;;
esac
# No message says the fallback blocks less than that
understated="$(grep -nE 'only every private network|and nothing else' "$REPO_DIR/vm/agent-net")"
[ -z "$understated" ] || bad "these lines say the boot fallback blocks less than FALLBACK_BLOCKED: $understated"
ALL_BLOCKED="so it blocks $FALLBACK_BLOCKED, for sb-agent"

says active yes "firewall is ON"
says active no "firewall is OFF"
says active broken "firewall is OFF"
says active unknown "Only root can see that: sudo agent-net status" "firewall is ON"
says active yes "firewall is ON" "Only root can see that"

says failed yes "$ALL_BLOCKED"
says failed no "firewall is OFF" "$ALL_BLOCKED"
says failed broken "firewall is OFF" "$ALL_BLOCKED"
says failed unknown "only root can check" "$ALL_BLOCKED"

says inactive yes "firewall is ON"
says inactive no "firewall is OFF"
says inactive unknown "firewall is OFF"

# rules_loaded must see each family, and the jump must come first: ufw's chains accept new connections
check_loaded() {
    local rc=0
    RULES="$1"; RULES6="$2"
    rules_loaded || rc=$?
    if [ "$rc" -eq "$3" ]; then
        echo "pass: IPv4 $1, IPv6 $2: rules_loaded returns $3"
    else
        bad "IPv4 $1, IPv6 $2: rules_loaded returned $rc, wanted $3"
    fi
}
check_loaded yes first 0
check_loaded no first 1
check_loaded yes missing 1
check_loaded yes behind 1
check_loaded broken first 1

# agent-net loaded: the count of refused packets when the rules are in force, else a failure
iptables() {
    case "$*" in
      *" -L "*) printf 'Chain\n pkts bytes target\n   9 540 LOG all\n   3 180 REJECT all\n' ;;
      *" -S sb-agent-"*) chain_rules "${!#}" ;;
      *) echo "-A OUTPUT -j $OUT_CHAIN" ;;
    esac
}
RULES=yes; RULES6=first
if [ "$(loaded_main)" = 7 ]; then
    echo "pass: agent-net loaded counts what REJECT refused, in both families"
else
    bad "agent-net loaded printed '$(loaded_main)', wanted 7"
fi
RULES6=missing
if (loaded_main) >/dev/null 2>&1; then
    bad "agent-net loaded succeeded with the rules not in force"
else
    echo "pass: agent-net loaded fails when the rules aren't in force"
fi

# deputies STATE RUNNING WANT...: agent-net deputies must print these units, and fail if there are any
deputies() {
    local out rc state="$1" running="$2" want=0
    shift 2
    [ $# -eq 0 ] || want=1
    DEPUTY_STATE="$state"; DEPUTY_RUNNING="$running"
    out="$(main deputies)"; rc=$?
    if [ "${out//$'\n'/ }" = "$*" ] && [ "$rc" -eq "$want" ]; then
        echo "pass: deputies, state '$state', running '$running'"
    else
        bad "deputies, state '$state', running '$running': exit $rc, printed: $out"
    fi
    DEPUTY_STATE=masked; DEPUTY_RUNNING=""
}
deputies masked ""
deputies masked-runtime ""
deputies not-found ""
# Disabled isn't off: a socket or D-Bus can still start it
deputies enabled "" "${DEPUTY_UNITS[@]}"
deputies disabled "" "${DEPUTY_UNITS[@]}"
# Masking doesn't stop what's running
deputies masked cups.service cups.service
# systemctl gives no answer when it can't look; a missing unit gives not-found
deputies "" "" "${DEPUTY_UNITS[@]}"

RULES6=first
DEPUTY_STATE=enabled
says active yes "aren't turned off (avahi-daemon.socket" "are off"
# Its fix, install, also turns the detect timer back on
says active yes "sudo agent-net install (this also turns on $DETECT_TIMER)"
DEPUTY_STATE=masked; DEPUTY_RUNNING=cups.service
says active yes "aren't turned off (cups.service)" "are off"
DEPUTY_RUNNING=""
says active yes "are off" "aren't turned off"

# installs MASK STOP WANT_RC TEXT [NOT_TEXT]: how install ends and what it says, when turning
# DEPUTY_UNITS off ends with these statuses
ensure_installed() { :; }
read_config() { :; }
read_detected() { :; }
systemd_running() { true; }
installs() {
    local out rc
    MASK_RC="$1"; STOP_RC="$2"
    strict "$T/install-out" install_main; rc=$?; out="$(cat "$T/install-out")"
    case "$out" in
      *"$4"*)
        case "$out" in
          *"${5:-(nothing to rule out)}"*) ;;
          *)
            if [ "$rc" -eq "$3" ]; then
                echo "pass: install, mask $1, stop $2: exit $rc, says $4"
                return
            fi ;;
        esac ;;
    esac
    bad "install, mask $1, stop $2: exit $rc, wanted $3: $out"
}
installs 0 0 0 "Turned off" "couldn't"
installs 0 0 0 "is set up"
# The rest still gets done, then it fails, so a VM with this gap doesn't finish building
installs 1 0 1 "is set up" "Turned off"
installs 1 0 1 "sudo systemctl mask --now"
installs 0 1 0 "stay off from the next boot"

# PackageKit's apt hook is moved aside, so apt doesn't print PackageKit's error after every run
dpkg-divert() { printf '%s\n' "$*" >>"$T/diverts"; }
mkdir -p "$T/etc/apt/apt.conf.d"
: >"$PACKAGEKIT_APT_HOOK"
: >"$T/diverts"
MASK_RC=0 STOP_RC=0 turn_off_deputies
grep -qxF -- "--quiet --local --rename --divert $T/etc/apt/apt.conf.d/20packagekit.disabled --add $T/etc/apt/apt.conf.d/20packagekit" \
    "$T/diverts" || bad "PackageKit's apt hook wasn't moved aside: $(cat "$T/diverts")"
rm -f "$PACKAGEKIT_APT_HOOK"
: >"$T/diverts"
MASK_RC=0 STOP_RC=0 turn_off_deputies
[ ! -s "$T/diverts" ] || bad "a hook that's gone (or already moved) was moved again"
installs 0 0 0 "sudo dpkg-divert --rename --remove /etc/apt/apt.conf.d/20packagekit"
unset -f dpkg-divert

# The kernel protocols the rules can't match can't load, and install and apply write that
install_module_block
for module in "${BLOCKED_MODULES[@]}"; do
    grep -qx "install $module /bin/false" "$MODPROBE_CONF" || bad "the module block doesn't stop $module"
done
[ "$MODPROBE_CONF" = "$T/etc/modprobe.d/sb-agent-net.conf" ] || bad "the module block went to $MODPROBE_CONF"
sed -n '/^ensure_installed() {$/,/^}$/p' "$REPO_DIR/vm/agent-net" | grep -qx '    install_module_block' ||
    bad "install and apply don't write the module block"

# A time limit would kill apply --boot before its fallback runs
case "$(service_unit)" in
  *$'\n'TimeoutStartSec=infinity$'\n'*) echo "pass: the boot service has no time limit" ;;
  *) bad "the boot service has a time limit" ;;
esac
# nftables.service's "flush ruleset" would remove the rules if it ran after them, and so would
# netfilter-persistent.service's flush
for unit in nftables.service netfilter-persistent.service; do
    case "$(service_unit)" in
      *$'\n'After=*" $unit"[$' \n']*) echo "pass: the boot service starts after $unit" ;;
      *) bad "the boot service doesn't start after $unit" ;;
    esac
done

exit "$FAILED"
