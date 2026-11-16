#!/bin/bash
# Tests verify-vm's firewall checks:
# - what each probe's result means, over IPv4 and IPv6, TCP, UDP and multicast, and from a rootless
#   container's UID (quick refusals only);
# - the proof with the firewall's counter, for sb-agent and a container's UID;
# - that printing, mDNS and PackageKit are off (agent-net deputies);
# - that the kernel protocols agent-net blocks can't be opened (none is opened here).
#
# verify-vm belongs in the VM, so this copies out only the probe functions and runs them with timeout
# replaced by a shell function. Every probe goes through timeout, so nothing is sent, and podman and
# bash aren't started: the stub prints the error a real probe would have seen.

# The copied-out functions, which ShellCheck doesn't follow, call these and read these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"

for name in probe_address no_ipv6_route probe_blocked probe_udp probe_udp_paths subordinate_connect \
    probe_subordinate_uid prove_subordinate_refused check_rules_loaded check_deputies check_kernel_sockets \
    wholly_allowed check_detected check_private_blocked pick_probe has_family probe_rootless via_nat64 \
    check_gateway_allows; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$VERIFY")"
    if [ -z "$fn" ]; then
        bad "verify-vm has no $name"
    else
        # Only defines the function: nothing else in verify-vm is copied
        eval "$fn"
    fi
done
if [ "$FAILED" -ne 0 ]; then
    exit 1
fi

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; }
warn() { echo "WARN: $1"; }
skip() { echo "SKIP: $1"; }
# %N doesn't work with a Mac's date, and the elapsed time isn't what this tests
date() { echo 1000000000000; }
podman() { :; }
setpriv() { :; }
# setsid and env pass the command on, so the container probe still ends at the timeout stand-in
setsid() { [ "$1" = -w ] || bad "setsid was run without -w: $*"; shift; "$@"; }
env() { while [ $# -gt 0 ] && [[ "$1" == *=* ]]; do shift; done; "$@"; }

# timeout stands in for the whole probe: it logs what would have run, and "fails" as told
OUT="" RC=0
timeout() {
    printf '%s\n' "$*" >>"$T/calls"
    printf '%s\n' "$OUT"
    return "$RC"
}

# says WANT TEXT: a result must start with WANT (PASS, FAIL, WARN, SKIP, or nothing) and contain TEXT
says() {
    local want="$1" text="$2" got="$3"
    case "$got" in
        "$want"*"$text"*) ;;
        *) bad "wanted $want with \"$text\", got: ${got:-nothing}" ;;
    esac
}

# --- TCP ---
IPV6_UNROUTED=false
OUT="bash: line 1: connect: No route to host" RC=1
says PASS "the firewall refused sb-agent's connection into 10.0.0.0/8 (to 10.0.0.1 port 9" "$(probe_blocked 10.0.0.0/8)"
# It says what it tried, as an allowed port isn't probed: no "can't reach" for the whole network
case "$(probe_blocked 10.0.0.0/8)" in *"can't reach"*) bad "the TCP probe's PASS claims more than it tried" ;; esac
OUT="" RC=0
says FAIL "connected to" "$(probe_blocked 10.0.0.0/8)"
OUT="bash: line 1: connect: Connection refused" RC=1
says FAIL "wasn't refused" "$(probe_blocked 10.0.0.0/8)"
OUT="bash: line 1: connect: Permission denied" RC=1
says FAIL "wasn't refused" "$(probe_blocked 10.0.0.0/8)"

OUT="bash: line 1: connect: Permission denied" RC=1
says PASS "refused sb-agent's connection into fc00::/7" "$(probe_blocked fc00::/7)"
OUT="bash: line 1: connect: No route to host" RC=1
says FAIL "wasn't refused" "$(probe_blocked fc00::/7)"
OUT="" RC=0
says FAIL "connected to" "$(probe_blocked fc00::/7)"

# No IPv6 route: nothing left the VM, and it says so once, not once per network
OUT="bash: line 1: connect: Network is unreachable" RC=1
probe_blocked fc00::/7 >"$T/one"
probe_blocked fec0::/10 >"$T/two"
says SKIP "no IPv6 route" "$(cat "$T/one")"
[ ! -s "$T/two" ] || bad "no IPv6 route: said so twice"
IPV6_UNROUTED=false

# Over IPv4, that isn't the firewall's doing, so it's still a failure
OUT="bash: line 1: connect: Network is unreachable" RC=1
says FAIL "wasn't refused" "$(probe_blocked 10.0.0.0/8)"

# --- Addresses, and exceptions in both families ---
[ "$(probe_address fc00::/7)" = fc00::1 ] || bad "probe_address: wrong first IPv6 address"
[ "$(probe_address fc00::/7 fc00::1)" = fc00::2 ] || bad "probe_address: ignored an IPv6 exception"
[ "$(probe_address 10.0.0.0/8 10.0.0.1)" = 10.0.0.2 ] || bad "probe_address: ignored an IPv4 exception"
[ -z "$(probe_address fd00::5/128 fd00::5)" ] || bad "probe_address: an all-allowed network still gave an address"
[ "$(probe_address 64:ff9b::c612:0/111)" = 64:ff9b::c612:1 ] || bad "probe_address got $(probe_address 64:ff9b::c612:0/111)"
[ "$(probe_address 64:ff9b::c0a8:0/112)" = 64:ff9b::c0a8:1 ] || bad "probe_address: wrong NAT64 address"

# --- UDP ---
OUT="bash: line 1: printf: write error: Operation not permitted" RC=1
says PASS "can't send UDP" "$(probe_udp 10.0.0.1 "in 10.0.0.0/8")"
OUT="bash: line 1: printf: write error: No route to host" RC=1
says PASS "can't send UDP" "$(probe_udp 10.0.0.1 "in 10.0.0.0/8")"
OUT="" RC=0
says FAIL "sent a UDP packet" "$(probe_udp 10.0.0.1 "in 10.0.0.0/8")"
OUT="bash: line 1: something new" RC=1
says WARN "something new" "$(probe_udp 10.0.0.1 "in 10.0.0.0/8")"
OUT="bash: line 1: connect: Network is unreachable" RC=1
says SKIP "no IPv6 route" "$(probe_udp fc00::1 "in fc00::/7")"
OUT="bash: line 1: connect: Network is unreachable" RC=1
says WARN "unreachable" "$(probe_udp 10.0.0.1 "in 10.0.0.0/8")"

# One network of each family, never fe80::, then multicast
OUT="bash: line 1: printf: write error: Operation not permitted" RC=1
: >"$T/calls"
probe_udp_paths "$(printf 'fe80::/10\n10.0.0.0/8\n172.16.0.0/12\nfc00::/7\n')" >"$T/out"
for host in 10.0.0.1 fc00::1 224.0.0.1 ff05::1; do
    grep -q "_ $host\$" "$T/calls" || bad "probe_udp_paths didn't probe $host"
done
[ "$(wc -l <"$T/calls" | tr -d ' ')" -eq 4 ] || bad "probe_udp_paths: wrong number of probes"
: >"$T/calls"
probe_udp_paths 10.0.0.0/8 224.0.0.1/32 >"$T/out"
grep -q '_ 224.0.0.1$' "$T/calls" && bad "probe_udp_paths probed multicast that an exception allows"
# A first line that isn't a network (a typo the rules leave out) doesn't drop the probe: the next
# block is tried
: >"$T/calls"
probe_udp_paths "$(printf '203.0.113.700\n10.0.0.0/8\n')" >"$T/out"
grep -q '_ 10.0.0.1$' "$T/calls" || bad "probe_udp_paths dropped the IPv4 probe for a typo in the first line: $(cat "$T/calls")"
# With every first address allowed, a line says the probe didn't run; a family with no block says
# nothing, as its own warning covers that
probe_udp_paths 10.0.0.0/8 10.0.0.0/16 >"$T/out"
says SKIP "UDP into a blocked IPv4 network" "$(grep -v multicast "$T/out")"
grep -q 'IPv6' "$T/out" && bad "probe_udp_paths said an IPv6 probe didn't run with no IPv6 block: $(cat "$T/out")"

# --- A rootless container's UID ---
# The inner bash prints the connection's error, then "rc=N ms=N" for the connection alone. Only a
# quick refusal passes: a missing host gives the same error, after about 3 seconds.
: >"$T/calls"
OUT=$'bash: line 1: connect: No route to host\nrc=1 ms=1020' RC=0
says PASS "refused in 1020 ms" "$(probe_subordinate_uid 10.0.0.0/8)"
grep -q 'podman unshare setpriv --reuid=1 --regid=1' "$T/calls" || bad "the container probe doesn't run as a subordinate UID"
: >"$T/calls"
says PASS "refused in 1020 ms" "$(probe_rootless "$(printf 'fc00::/7\n10.0.0.0/8')")"
grep -q '_ 10\.0\.0\.1$' "$T/calls" || bad "probe_rootless didn't probe the first blocked IPv4 network's address"
says SKIP "rootless containers: in each blocked IPv4 network, the first addresses are allowed exceptions" \
    "$(probe_rootless 10.0.0.0/8 10.0.0.0/16)"
says SKIP "rootless containers: no blocked IPv4 network to try" "$(probe_rootless fc00::/7)"
says SKIP "rootless containers: no blocked IPv4 network to try" "$(probe_rootless "")"
if has_family 4 ""; then bad "has_family found an IPv4 network in an empty list"; fi
if has_family 6 ""; then bad "has_family found an IPv6 network in an empty list"; fi
OUT=$'bash: line 1: connect: No route to host\nrc=1 ms=3078' RC=0
says WARN "a missing host answers the same way" "$(probe_subordinate_uid 10.0.0.0/8)"
OUT=$'\nrc=0 ms=5' RC=0
says FAIL "connected to" "$(probe_subordinate_uid 10.0.0.0/8)"
OUT=$'bash: line 1: connect: Connection refused\nrc=1 ms=4' RC=0
says FAIL "wasn't stopped" "$(probe_subordinate_uid 10.0.0.0/8)"
OUT="" RC=124
says FAIL "no answer in 20 seconds" "$(probe_subordinate_uid 10.0.0.0/8)"
OUT=$'bash: line 1: connect: Network is unreachable\nrc=1 ms=1' RC=0
says WARN "couldn't tell" "$(probe_subordinate_uid 10.0.0.0/8)"
# podman not working isn't the firewall failing
OUT="Error: cannot set up namespace" RC=125
says SKIP "couldn't run" "$(probe_subordinate_uid 10.0.0.0/8)"
unset -f setpriv
if ! command -v setpriv >/dev/null 2>&1; then
    says SKIP "isn't installed" "$(probe_subordinate_uid 10.0.0.0/8)"
fi

# --- Proving the firewall itself refuses sb-agent ---
# sudo stands in for root: COUNT is the refused-packets counter, in force or not, and only a
# connection made as sb-agent raises it, when REFUSES is true. AGENT_OUT and AGENT_RC are what that
# connection gives, and AGENT_LOSES_COUNT makes the counter unreadable after it. A rootless
# container's connection raises it when REFUSES_CONTAINER is true; CONTAINER_OUT and CONTAINER_RC
# are what it gives, as for probe_subordinate_uid, PODMAN_OK says if podman is installed, and
# LOSES_COUNT makes the counter unreadable after it.
SUDO_OK=true COUNT_FILE="$T/count" LOADED=true REFUSES=true
REFUSES_CONTAINER=true PODMAN_OK=true LOSES_COUNT=false CONTAINER_RC=0 AGENT_LOSES_COUNT=false
AGENT_OUT="bash: line 1: connect: No route to host" AGENT_RC=1
CONTAINER_OUT=$'bash: line 1: connect: No route to host\nrc=1 ms=1020'
sudo() {
    printf 'sudo %s\n' "$*" >>"$T/calls"
    # A command run as sb-agent mustn't get what's typed in sb-admin's terminal
    case "$*" in
      "-n -u sb-agent "*) if IFS= read -r line; then printf 'sb-agent read: %s\n' "$line" >>"$T/calls"; fi ;;
    esac
    [ "$SUDO_OK" = true ] || return 1
    case "$*" in
      "-n true") ;;
      "-n -u sb-agent id -un") echo sb-agent ;;
      "-n agent-net loaded") [ "$LOADED" = true ] || return 1; cat "$COUNT_FILE" ;;
      "-n -u sb-agent timeout 5 bash -c "*)
        if [ "$REFUSES" = true ]; then echo $(($(cat "$COUNT_FILE") + 1)) >"$COUNT_FILE"; fi
        if [ "$AGENT_LOSES_COUNT" = true ]; then rm -f "$COUNT_FILE"; fi
        printf '%s\n' "$AGENT_OUT"
        return "$AGENT_RC" ;;
      "-n -u sb-agent sh -c "*) [ "$PODMAN_OK" = true ] ;;
      "-n -u sb-agent setsid -w env CONTAINERS_CONF=/usr/share/containers/containers.conf timeout 20 podman unshare setpriv --reuid=1 "*)
        # As in the VM, where sb-agent can't enter sb-admin's home: podman stops at once
        if [ "$PWD" != / ]; then echo "cannot chdir to $PWD: Permission denied"; return 125; fi
        if [ "$REFUSES_CONTAINER" = true ]; then echo $(($(cat "$COUNT_FILE") + 1)) >"$COUNT_FILE"; fi
        if [ "$LOSES_COUNT" = true ]; then rm -f "$COUNT_FILE"; fi
        printf '%s\n' "$CONTAINER_OUT"
        return "$CONTAINER_RC" ;;
      *) unexpected "sudo $*" ;;
    esac
}
loaded_check() {
    echo 5 >"$COUNT_FILE"
    : >"$T/calls"
    check_rules_loaded "$@"
}

ME=sb-agent
says SKIP "only root can look" "$(loaded_check 10.0.0.0/8)"
[ ! -s "$T/calls" ] || bad "sb-agent's run called sudo"
ME=sb-admin SUDO_OK=false
says SKIP "run sudo -v" "$(loaded_check 10.0.0.0/8)"
SUDO_OK=true LOADED=false
says FAIL "aren't in force" "$(loaded_check 10.0.0.0/8)"
LOADED=true
out="$(loaded_check 10.0.0.0/8)"
says PASS "rules are in force" "$(head -n 1 <<<"$out")"
says PASS "rose from 5 to 6" "$(sed -n 2p <<<"$out")"
grep -q '^sudo -n -u sb-agent timeout 5 bash -c .* _ 10\.0\.0\.1$' "$T/calls" ||
    bad "the connection wasn't made as sb-agent, to the network's first address"
REFUSES=false
says FAIL "stayed at 5" "$(loaded_check 10.0.0.0/8 | sed -n 2p)"
REFUSES=true
says SKIP "no blocked IPv4 address" "$(loaded_check "" | tail -n 1)"
says SKIP "no blocked IPv4 address" "$(loaded_check fc00::/7 | tail -n 1)"
# python3 failing isn't "nothing to try": the proof didn't run, so it fails
python3() { return 1; }
says FAIL "couldn't pick a blocked address" "$(loaded_check 10.0.0.0/8 | tail -n 1)"
says FAIL "couldn't pick a blocked IPv4 address for the UDP probe" "$(probe_udp_paths 10.0.0.0/8)"
( wholly_allowed 10.0.0.0/8 0.0.0.0/0 ) && bad "wholly_allowed hid python3's failure"
# and check_firewall fails rather than pass "every private network is blocked" untested
PRIVATE_NETWORKS=(10.0.0.0/8) NET_CONF=/etc/sb-agent-net.conf
out="$(check_private_blocked 10.0.0.0/8 "" "" 0.0.0.0/0)"
says FAIL "couldn't check whether the allowed networks" "$out"
case "$out" in *"every private network is blocked"*) bad "a broken python3 still passed the private networks: $out" ;; esac
unset -f python3
says PASS "every private network is blocked" "$(check_private_blocked 10.0.0.0/8 "" "")"
says WARN "sb-agent can reach all of 10.0.0.0/8 after all" "$(check_private_blocked 10.0.0.0/8 "" "" 0.0.0.0/0)"
# A port allow over a whole private network opens that port on every device there, the router's
# admin page included: it warns too; one address doesn't
says WARN "sb-agent can reach 443/tcp on every device in 10.0.0.0/8" "$(check_private_blocked 10.0.0.0/8 "" "10.0.0.0/8 443 tcp")"
says PASS "every private network is blocked" "$(check_private_blocked 10.0.0.0/8 "" "10.1.2.3 443 tcp")"
# Two ports on it: one warning, with both, and the rule's address as the rules file has it
out="$(check_private_blocked 10.0.0.0/8 "" "$(printf '10.0.0.0/8 80 tcp\n10.0.0.0/8 443 tcp')")"
says WARN "sb-agent can reach 80/tcp 443/tcp on every device in 10.0.0.0/8" "$out"
[ "$(grep -c '^WARN' <<<"$out")" -eq 1 ] || bad "two port allows on one network gave more than one warning: $out"
# A blocked single address (the router's) with a port allowed on it: the warning names the rule
says WARN "sb-agent can reach 443/tcp on 192.168.1.1: the allows on 192.168.1.1 cover it" \
    "$(check_private_blocked "$(printf '10.0.0.0/8\n192.168.1.1')" "" "192.168.1.1 443 tcp" | grep 192.168.1.1)"
# An allow over a network agent-net detect blocks, such as this network's public address, which
# leads back into the router: a warning, and check_detected doesn't pass it
says WARN "sb-agent can reach all of 203.0.113.7, which agent-net detect blocks" \
    "$(check_private_blocked 10.0.0.0/8 203.0.113.7 "" 203.0.113.0/24)"
says WARN "sb-agent can reach 443/tcp on 203.0.113.7, which agent-net detect blocks" \
    "$(check_private_blocked 10.0.0.0/8 203.0.113.7 "203.0.113.7 443 tcp")"
check_private_blocked 10.0.0.0/8 "$(printf '203.0.113.7\n2001:db8:1::/48')" "203.0.113.7 443 tcp" >/dev/null
[ "$DETECTED_OPENED" = 203.0.113.7 ] || bad "check_private_blocked didn't name the detected network an allow opens: '$DETECTED_OPENED'"
check_private_blocked 10.0.0.0/8 203.0.113.7 "10.1.2.3 443 tcp" >/dev/null
[ -z "$DETECTED_OPENED" ] || bad "check_private_blocked named a detected network no allow opens: '$DETECTED_OPENED'"
# With bridged networking, an allow that holds the gateway reaches the router; with NAT, it's this
# host, so no warning
NETWORK_MODE=bridged
says WARN "the allows on 192.168.1.1 (443/tcp) hold this VM's gateway, 192.168.1.1" "$(check_gateway_allows 192.168.1.1 "" "192.168.1.1 443 tcp")"
says WARN "the allowed network 192.168.1.0/24 holds this VM's gateway, 192.168.1.1" "$(check_gateway_allows 192.168.1.1 192.168.1.0/24 "")"
[ -z "$(check_gateway_allows 192.168.1.1 192.168.2.0/24 "192.168.1.5 443 tcp")" ] || bad "an allow that doesn't hold the gateway was warned about"
# The NAT64 forms of IPv4 blocks and gateways count, as agent-net blocks them
says WARN "the allows on 64:ff9b::c0a8:101 (443/tcp) hold this VM's gateway, 192.168.1.1 in its NAT64 form" \
    "$(check_gateway_allows 192.168.1.1 "" "64:ff9b::c0a8:101 443 tcp")"
NETWORK_MODE=nat
[ -z "$(check_gateway_allows 192.168.122.1 "" "192.168.122.1 8080 tcp")" ] || bad "with NAT, an allow of the gateway (this host) was warned about"
says WARN "sb-agent can reach all of 203.0.113.7, which agent-net detect blocks (such as this network's public address, which leads back into your router) after all: the allowed network 64:ff9b::cb00:7100/120 covers it in its NAT64 form" \
    "$(check_private_blocked 10.0.0.0/8 203.0.113.7 "" 64:ff9b::cb00:7100/120)"
says WARN "sb-agent can reach 443/tcp on 203.0.113.7, which agent-net detect blocks" \
    "$(check_private_blocked 10.0.0.0/8 203.0.113.7 "64:ff9b::cb00:7107 443 tcp")"
# With no block lines at all, allows over the detected networks are still checked, and nothing
# passes
out="$(check_private_blocked "" 203.0.113.7 "" 203.0.113.0/24)"
says WARN "no networks are blocked" "$(head -n 1 <<<"$out")"
says WARN "sb-agent can reach all of 203.0.113.7, which agent-net detect blocks" "$(sed -n 2p <<<"$out")"
case "$out" in *PASS*) bad "with no block lines, check_private_blocked passed: $out" ;; esac
check_private_blocked "" 203.0.113.7 "" 203.0.113.0/24 >/dev/null
[ "$DETECTED_OPENED" = 203.0.113.7 ] || bad "with no block lines, the detected network an allow opens wasn't named: '$DETECTED_OPENED'"
# A first IPv4 block that isn't a network (a typo the rules leave out) is skipped, not blamed on
# python3: the next one is tried
out="$(loaded_check "$(printf '%s\n' 203.0.113.700 10.0.0.0/8)")"
says PASS "rose from 5 to 6" "$(sed -n 2p <<<"$out")"
out="$(loaded_check 10.0.0.0/8 10.0.0.1)"
says PASS "10.0.0.2" "$(sed -n 2p <<<"$out")"
# The counter counts every refused packet, so it can rise without this connection: the connection
# itself must have been refused
AGENT_OUT="" AGENT_RC=0
says FAIL "sb-agent connected to 10.0.0.1" "$(loaded_check 10.0.0.0/8 | sed -n 2p)"
AGENT_RC=124
says FAIL "no answer in 5 seconds" "$(loaded_check 10.0.0.0/8 | sed -n 2p)"
AGENT_OUT="bash: line 1: connect: Connection refused" AGENT_RC=1
says FAIL "(Connection refused)" "$(loaded_check 10.0.0.0/8 | sed -n 2p)"
AGENT_OUT="bash: line 1: connect: No route to host"
# A counter that can't be read afterwards isn't the firewall's fault
AGENT_LOSES_COUNT=true
says FAIL "the firewall's counter couldn't be read after sb-agent's connection" "$(loaded_check 10.0.0.0/8 | sed -n 2p)"
AGENT_LOSES_COUNT=false

# A rootless container's UID gets the same proof, after sb-agent's
container_check() { loaded_check 10.0.0.0/8 | sed -n 3p; }
says PASS "rootless container's UID going to 10.0.0.1 in 10.0.0.0/8 (its counter rose from 6 to 7)" "$(container_check)"
grep -q '^sudo -n -u sb-agent setsid -w env CONTAINERS_CONF=/usr/share/containers/containers.conf timeout 20 podman unshare setpriv --reuid=1 .* _ 10\.0\.0\.1$' "$T/calls" ||
    bad "the container's connection wasn't made as sb-agent's subordinate UID, to the same address"
REFUSES_CONTAINER=false
says FAIL "its counter stayed at 6" "$(container_check)"
CONTAINER_OUT="Error: cannot set up namespace" CONTAINER_RC=125
says SKIP "podman couldn't run as sb-agent" "$(container_check)"
# The counter can rise without this connection: its own result comes first, so an unrelated refused
# packet doesn't turn podman's failure, or a connection that wasn't refused, into a pass
REFUSES_CONTAINER=true
says SKIP "podman couldn't run as sb-agent" "$(container_check)"
CONTAINER_OUT="" CONTAINER_RC=124
says FAIL "no answer in 20 seconds" "$(container_check)"
CONTAINER_OUT=$'\nrc=0 ms=5' CONTAINER_RC=0
says FAIL "UID connected to 10.0.0.1" "$(container_check)"
CONTAINER_OUT=$'bash: line 1: connect: Connection refused\nrc=1 ms=4'
says FAIL "(Connection refused)" "$(container_check)"
CONTAINER_OUT=$'bash: line 1: connect: No route to host\nrc=1 ms=1020' CONTAINER_RC=0 REFUSES_CONTAINER=true
PODMAN_OK=false
says SKIP "podman or setpriv isn't installed" "$(container_check)"
PODMAN_OK=true LOSES_COUNT=true
says FAIL "couldn't be read" "$(container_check)"
LOSES_COUNT=false
# In sb-admin's run, over ssh -tt, nothing typed reaches what runs as sb-agent
loaded_check 10.0.0.0/8 <<<"what sb-admin typed" >/dev/null
grep -q '^sudo -n -u sb-agent ' "$T/calls" || bad "the firewall's proof ran nothing as sb-agent"
grep '^sb-agent read: ' "$T/calls" && bad "a command run as sb-agent got what was typed in sb-admin's terminal"

# --- agent-net's deputies ---
# agent-net stands in for itself: it prints DEPUTIES and exits with DEPUTIES_RC
DEPUTIES="" DEPUTIES_RC=0
agent-net() {
    [ "$*" = deputies ] || unexpected "agent-net $*"
    printf '%s' "$DEPUTIES"
    return "$DEPUTIES_RC"
}
says PASS "are off (agent-net deputies)" "$(check_deputies)"
DEPUTIES=$'cups.socket\ncups.service\n' DEPUTIES_RC=1
says FAIL "(cups.socket cups.service)" "$(check_deputies)"
says FAIL "sudo agent-net install" "$(check_deputies)"
DEPUTIES="" DEPUTIES_RC=2
says FAIL "couldn't tell" "$(check_deputies)"
# It has to run before anything in check_firewall can return early, for both accounts
sed -n '/^check_firewall() {$/,/^}$/p' "$VERIFY" | sed '/return$/q' | grep -qx '    check_deputies' ||
    bad "check_firewall doesn't run check_deputies first"

# --- Kernel protocols that send past the rules ---
# python3 stands in for itself, so nothing here loads a kernel module: it prints KS_OUT
KS_RC=0
python3() { printf '%s\n' "$KS_OUT"; return "$KS_RC"; }
KS_OUT=$'rxrpc blocked\nsmc blocked'
says PASS "protocols rxrpc smc can't be opened" "$(check_kernel_sockets)"
KS_OUT=$'rxrpc open\nsmc blocked'
says FAIL "protocols rxrpc can be opened" "$(check_kernel_sockets)"
KS_OUT=$'rxrpc blocked\nsmc error: [Errno 1] Operation not permitted'
says WARN "smc error" "$(check_kernel_sockets)"
KS_OUT="Traceback" KS_RC=1
says WARN "couldn't tell" "$(check_kernel_sockets)"
unset -f python3
# Its Python, with a stand-in socket that fails each family with the errno named (OK: it opens) and,
# like the kernel, refuses rxrpc without AF_INET as its protocol
KS_PY="$(sed -n "/^    local KERNEL_SOCKETS_PY='\$/,/^'\$/p" "$VERIFY" | sed '1d;$d')"
fake_sockets() {
    python3 -I -c '
import errno, socket, sys
results = {33: sys.argv[1], 43: sys.argv[2]}
class Opened:
    def close(self):
        pass
def fake(family, kind, proto=0):
    if family == 33 and proto != socket.AF_INET:
        raise OSError(errno.EPROTONOSUPPORT, "rxrpc wants AF_INET")
    if results[family] != "OK":
        code = getattr(errno, results[family])
        raise OSError(code, "stand-in")
    return Opened()
socket.socket = fake
exec(sys.argv[3])
' "$1" "$2" "$KS_PY"
}
[ "$(fake_sockets EAFNOSUPPORT EAFNOSUPPORT)" = $'rxrpc blocked\nsmc blocked' ] || bad "blocked protocols: $(fake_sockets EAFNOSUPPORT EAFNOSUPPORT)"
[ "$(fake_sockets OK EAFNOSUPPORT)" = $'rxrpc open\nsmc blocked' ] || bad "an open rxrpc: $(fake_sockets OK EAFNOSUPPORT)"
case "$(fake_sockets EAFNOSUPPORT EPERM)" in
    $'rxrpc blocked\nsmc error: '*) ;;
    *) bad "an smc refused for another reason: $(fake_sockets EAFNOSUPPORT EPERM)" ;;
esac
# It checks what agent-net blocks, and runs before anything in check_firewall can return early
blocked="$(sed -n 's/^BLOCKED_MODULES=(\(.*\))$/\1/p' "$REPO_DIR/vm/agent-net")"
checked="$(fake_sockets EAFNOSUPPORT EAFNOSUPPORT | awk '{ print $1 }' | paste -sd' ' -)"
[ -n "$blocked" ] && [ "$checked" = "$blocked" ] ||
    bad "verify-vm checks the kernel protocols '$checked', and agent-net blocks '$blocked'"
sed -n '/^check_firewall() {$/,/^}$/p' "$VERIFY" | sed '/return$/q' | grep -qx '    check_kernel_sockets' ||
    bad "check_firewall doesn't run check_kernel_sockets before it can return"

# --- Allowed networks that open a blocked one whole ---
# An IPv6 allow opens an IPv4 block in its NAT64 form, which agent-net blocks too: ::/0 holds those
out="$(wholly_allowed $'10.0.0.0/8\n192.168.0.0/16\nfc00::/7' 10.0.0.0/8 192.168.1.0/24 ::/0)"
[ "$out" = $'10.0.0.0/8 10.0.0.0/8\n10.0.0.0/8 ::/0\n192.168.0.0/16 ::/0\nfc00::/7 ::/0' ] || bad "wholly_allowed gave: $out"
out="$(wholly_allowed $'10.0.0.0/8\n192.168.0.0/16' fd00::/8 64:ff9b::a00:0/104)"
[ "$out" = '10.0.0.0/8 64:ff9b::a00:0/104' ] || bad "wholly_allowed with NAT64 forms gave: $out"
# A NAT64 form blocked on its own line is named for itself, not twice
out="$(wholly_allowed $'10.0.0.0/8\n64:ff9b::a00:0/104' 64:ff9b::/96)"
[ "$out" = '64:ff9b::a00:0/104 64:ff9b::/96' ] || bad "wholly_allowed named a NAT64 block twice: $out"
[ -z "$(wholly_allowed 10.0.0.0/8 10.20.0.0/16)" ] || bad "a narrower allow counted as opening 10.0.0.0/8"

# --- The detected address goes by agent-net detect's last lookup ---
# date stands in for GNU date, at 2026-11-06, so this runs the same on a Mac
epoch() { python3 -I -c 'import calendar, sys, time; print(calendar.timegm(time.strptime(sys.argv[1], "%Y-%m-%d")))' "$1"; }
NOW="$(epoch 2026-11-06)"
date() { if [ "$1" = -d ]; then epoch "$2"; else echo "$NOW"; fi; }
NET_DETECTED="$T/detected.conf" NET_LAST_LOOKUP="$T/last-lookup" NET_LAST_LOOKUP6="$T/last-lookup6"
: >"$NET_DETECTED"
looked() { if [ -n "$1" ]; then echo "$1" >"$NET_LAST_LOOKUP"; else rm -f "$NET_LAST_LOOKUP"; fi; }
looked "found 2026-11-06"; says PASS "found this network's public IPv4 address on 2026-11-06" "$(check_detected 203.0.113.7)"
looked "found 2026-11-04"; says PASS "on 2026-11-04" "$(check_detected 203.0.113.7)"
looked "found 2026-11-01"; says WARN "5 days ago" "$(check_detected 203.0.113.7)"
looked "failed 2026-11-06"; says WARN "last lookup, on 2026-11-06, failed" "$(check_detected 203.0.113.7)"
looked "found 2026-11-06"; says WARN "but an allow opens part of what it blocks: 203.0.113.7" "$(check_detected 203.0.113.7 203.0.113.7)"
looked ""; says WARN "hasn't looked up" "$(check_detected 203.0.113.7)"
looked "found yesterday"; says WARN "hasn't looked up" "$(check_detected 203.0.113.7)"
looked "found 2026-11-06"; says WARN "isn't detected yet" "$(check_detected "")"
rm "$NET_DETECTED"; says WARN "yet, so this network's public IPv4 address isn't blocked" "$(check_detected 203.0.113.7)"
# A failed IPv6 lookup with an IPv6 route is a warning; none (no IPv6) isn't
: >"$NET_DETECTED"
looked "found 2026-11-06"
echo "failed 2026-11-06" >"$NET_LAST_LOOKUP6"
case "$(check_detected 203.0.113.7)" in
  *$'\n'"WARN: agent-net detect's last IPv6 lookup, on 2026-11-06, failed"*) ;;
  *) bad "verify-vm doesn't warn about a failed IPv6 lookup: $(check_detected 203.0.113.7)" ;;
esac
echo "none 2026-11-06" >"$NET_LAST_LOOKUP6"
case "$(check_detected 203.0.113.7)" in *IPv6*) bad "verify-vm warns about IPv6 in a VM with none" ;; esac
date() { echo 1000000000000; }

no_unexpected
[ "$FAILED" -eq 0 ] && echo "firewall probes: ok"
exit "$FAILED"
