#!/bin/bash
# Tests agent-net's allow, block and remove commands (change_main in vm/agent-net): what they do to
# the rules file, what they say, and that they change nothing when something's wrong.
#
# Sources the real agent-net for its functions, with SB_AGENT_NET_TEST_ROOT pointing at a temp folder.
# Only what reaches the real system is stubbed: loading the rules, locking and services. Parsing,
# editing and writing the rules file are the real code. It refuses to run as root, so even a stub that
# went missing couldn't change this machine's firewall.

# agent-net, which ShellCheck doesn't follow here, reads these variables and calls these stubs
# shellcheck disable=SC2034,SC2154,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
if [ "$(id -u)" -eq 0 ]; then
    echo "skipped: this test doesn't run as root, so it can't touch a real firewall"
    exit 77
fi
# shellcheck source=tests/needs-vm-bash.sh
. "$REPO_DIR/tests/needs-vm-bash.sh"

SB_AGENT_NET_TEST_ROOT="$T"
# shellcheck source=/dev/null
. "$REPO_DIR/vm/agent-net"
# agent-net sets these, and this test checks failures itself
set +e +o pipefail

# What reaches the real system
APPLY_RC=0
apply_rules() { return "$APPLY_RC"; }
take_lock() { :; }
ensure_installed() { :; }
start_service_if_inactive() { :; }
systemctl() { echo active; }
iptables() { echo "-A OUTPUT -j $OUT_CHAIN"; }
ip6tables() { echo "-A OUTPUT -j $OUT_CHAIN"; }
ip() {
    case "$*" in
        *"route show default"*) echo "default via 192.168.122.1 dev enp1s0 proto dhcp" ;;
        *"addr show"*) echo "2: enp1s0 inet 192.168.122.50/24 brd 192.168.122.255 scope global" ;;
    esac
}

mkdir -p "$(dirname "$CONF")" "$(dirname "$DETECTED")"

# rules TEXT: starts with this rules file; no detected networks
rules() {
    printf '%b' "$1" >"$CONF"
    rm -f "$DETECTED"
}

# run ARGS...: agent-net ARGS, in a subshell as its die exits; sets RC, and its output is in $T/out
run() {
    strict "$T/out" change_main "$@"
    RC=$?
}

has() { grep -qxF -- "$1" "$CONF" || bad "the rules file has no line: $1"; }
# The file's header comment has examples in it, so this looks at the rules only
hasnt() { if grep -v '^#' "$CONF" | grep -qF -- "$1"; then bad "the rules file shouldn't have: $1"; fi; }
says() { grep -qF -- "$1" "$T/out" || bad "no \"$1\" in: $(cut -c1-160 "$T/out" | head -n 3)"; }
ok() { [ "$RC" -eq 0 ] || bad "$1: exit status $RC: $(head -n 2 "$T/out" | cut -c1-140)"; }
refused() { [ "$RC" -ne 0 ] || bad "$1: wasn't refused"; }

# unchanged NAME: the rules file is what $T/before says
unchanged() { cmp -s "$CONF" "$T/before" || bad "$1: the rules file changed"; }

START='block-network 10.0.0.0/8 private network\nblock-network fc00::/7 private IPv6 networks\n'

# --- allow ---
rules "$START"
run allow 10.20.1.5:8443
ok "allow an address and port"
has "allow 10.20.1.5 8443 tcp"
has "block-network 10.0.0.0/8 private network"
says "sb-agent's firewall rules now:"

rules "$START"
run allow 10.20.0.0/16
ok "allow a network"
has "allow-network 10.20.0.0/16"

rules "$START"
run allow 10.1.1.1:53/udp '[fd00::5]:8443'
ok "allow several rules at once"
has "allow 10.1.1.1 53 udp"
has "allow fd00::5 8443 tcp"

rules "$START"
run allow 10.20.1.5:8443
run allow 10.20.1.5:8443
[ "$(grep -c '^allow 10.20.1.5 8443 tcp' "$CONF")" -eq 1 ] || bad "allowing twice made two rules"

# A port allowed across a blocked network is open on every device there, the router included
rules "$START"
run allow 10.0.0.0/8:443
ok "allow a port across a blocked network"
says "opens port 443/tcp on every device in networks sb-agent's firewall blocks, such as your router's admin page: 10.0.0.0/8"
rules "$START"
run allow 10.20.1.5:8443
if grep -q "on every device" "$T/out"; then bad "a port on one address got the every-device warning"; fi
# One blocked address, such as the router's: it names that one, not every device
rules "${START}block-network 10.1.1.1 the router\n"
run allow 10.1.1.1:443
ok "allow a port on a blocked address"
says "10.1.1.1:443 opens port 443/tcp on 10.1.1.1, which sb-agent's firewall blocks."
if grep -q "on every device" "$T/out"; then bad "a port on one blocked address was called open on every device: $(cat "$T/out")"; fi
# The NAT64 form of an IPv4 block counts, as agent-net blocks that too
rules "$START"
run allow '[64:ff9b::/96]:443'
says "opens port 443/tcp on every device in networks sb-agent's firewall blocks, such as your router's admin page: 10.0.0.0/8"
# Part of a blocked network, such as the LAN /24 the router is in: a note, not a warning
rules "$START"
run allow 10.20.0.0/16:443
ok "allow a port on part of a blocked network"
says "Note: 10.20.0.0/16:443 opens part of 10.0.0.0/8, which sb-agent's firewall blocks: sb-agent can reach every device in 10.20.0.0/16 on port 443/tcp, your router too if it's there."
if grep -qi "warning" "$T/out"; then bad "part of a blocked network got a warning: $(cat "$T/out")"; fi
rules "$START"
run allow 10.20.0.0/16
says "Note: 10.20.0.0/16 opens part of 10.0.0.0/8, which sb-agent's firewall blocks: sb-agent can reach every device in 10.20.0.0/16, your router too if it's there."
rules "$START"
run allow 10.20.1.5:8443
if grep -q "opens part of" "$T/out"; then bad "one address got the part-of-a-network note"; fi

# --- block ---
rules "$START"
run block 203.0.113.0/24
ok "block a network"
has "block-network 203.0.113.0/24"

rules "$START"
run block 192.168.1.1:443
ok "block an address and port"
has "block 192.168.1.1 443 tcp"

# The file keeps its order: blocked networks, allowed networks, allows, blocks
rules 'block 1.1.1.1 53 tcp\nallow 2.2.2.2 53 tcp\nallow-network 10.1.0.0/16\nblock-network 10.0.0.0/8\n'
run allow 10.20.1.5:8443
sed -n '/^[a-z]/p' "$CONF" | cut -d' ' -f1 | uniq >"$T/order"
printf 'block-network\nallow-network\nallow\nblock\n' >"$T/want"
cmp -s "$T/order" "$T/want" || bad "the rules file isn't in order: $(tr '\n' ' ' <"$T/order")"

# --- An address and port are allowed or blocked, not both ---
rules "${START}block 10.20.1.5 8443 tcp\n"
run allow 10.20.1.5:8443
ok "allow over a block"
has "allow 10.20.1.5 8443 tcp"
hasnt "block 10.20.1.5 8443 tcp"
says "this replaced the rule blocking 10.20.1.5:8443"

rules "${START}allow 10.20.1.5 8443 tcp\n"
run block 10.20.1.5:8443
ok "block over an allow"
has "block 10.20.1.5 8443 tcp"
hasnt "allow 10.20.1.5 8443 tcp"
says "this replaced the rule allowing 10.20.1.5:8443"

rules "${START}allow-network 10.20.0.0/16\n"
run block 10.20.0.0/16
has "block-network 10.20.0.0/16"
hasnt "allow-network 10.20.0.0/16"

# --- remove ---
rules "${START}allow 10.20.1.5 8443 tcp\n"
run remove 10.20.1.5:8443
ok "remove a rule"
hasnt "10.20.1.5"

rules "${START}allow 10.20.1.5 8443 tcp\nallow 10.20.1.6 8443 tcp\n"
run remove 10.20.1.5:8443 10.20.1.9:1
ok "remove one that's there and one that isn't"
hasnt "10.20.1.5"
has "allow 10.20.1.6 8443 tcp"
says "there's no rule for 10.20.1.9:1 (TCP)"

rules "${START}allow 10.20.1.5 8443 tcp\nblock 10.20.1.5 8443 tcp\n"
run remove 10.20.1.5:8443
ok "remove with both an allow and a block, from a file edited by hand"
hasnt "10.20.1.5"
says "had a rule allowing it and one blocking"

rules "$START"
cp "$CONF" "$T/before"
run remove 10.20.1.5:8443
refused "remove with nothing to remove"
says "nothing was changed"
unchanged "remove with nothing to remove"

rules "$START"
printf 'block-network 203.0.113.7 public IPv4 of this network\n' >"$DETECTED"
run remove 203.0.113.7
says "agent-net detect found it"

# A block of every address on a port can be removed too, though it can't be allowed
for rule in 0.0.0.0/0:25 '[::/0]:25'; do
    rules "$START"
    run block "$rule"
    ok "block $rule"
    grep -qE '^block (0\.0\.0\.0|::)/0 25 tcp$' "$CONF" || bad "block $rule didn't write its rule"
    run remove "$rule"
    ok "remove $rule"
    hasnt " 25 tcp"
done

# --- --private ---
rules ""
run block --private
ok "block --private"
for net in 10.0.0.0/8 192.168.0.0/16 fc00::/7 fe80::/10 198.18.0.0/15 64:ff9b::c0a8:0/112; do
    grep -q "^block-network $net " "$CONF" || bad "block --private didn't block $net"
done
has "block-network 192.168.0.0/16 private network (most home and office routers)"

rules "$START"
run block --private --label mine
grep -q '^block-network 192.168.0.0/16 mine$' "$CONF" || bad "--label doesn't reach --private's rules"

rules "$(python3 -I "$NETRULE" private | awk -F'\t' '{print "block-network " $1 " " $2 "\\n"}' | tr -d '\n')"
run remove --private
ok "remove --private"
hasnt "block-network"

rules "$START"
cp "$CONF" "$T/before"
run allow --private
refused "allow --private"
says "--private works with block and remove"
unchanged "allow --private"

# --- --label ---
rules "$START"
run allow 10.20.1.5:8443 --label 'build server'
has "allow 10.20.1.5 8443 tcp build server"

rules "$START"
run allow 10.20.1.5:8443 --label='build server'
has "allow 10.20.1.5 8443 tcp build server"

rules "${START}allow 10.20.1.5 8443 tcp old label\n"
run allow 10.20.1.5:8443 -l 'new label'
has "allow 10.20.1.5 8443 tcp new label"
hasnt "old label"

rules "${START}allow 10.20.1.5 8443 tcp kept\n"
run allow 10.20.1.5:8443
has "allow 10.20.1.5 8443 tcp kept"

rules "${START}allow 10.20.1.5 8443 tcp\n"
cp "$CONF" "$T/before"
run remove 10.20.1.5:8443 --label x
refused "remove --label"
says "--label works with allow and block"
unchanged "remove --label"

rules "$START"
run allow 10.20.1.5:8443 --label
refused "--label with no text"
says "--label needs the label's text"

# --- What's wrong is caught before anything changes ---
rules "$START"
cp "$CONF" "$T/before"
run allow 10.20.1.5:8443 not-an-address
[ "$RC" -eq 2 ] || bad "a bad rule: exit status $RC, wanted 2"
unchanged "one good rule and one bad one"

run allow
[ "$RC" -eq 2 ] || bad "no rule: exit status $RC, wanted 2"
says "give at least one RULE"
unchanged "no rule"

run allow --unknown 10.20.1.5:8443
refused "an unknown option"
says "unknown option '--unknown'"
unchanged "an unknown option"

run allow -- --not-an-option
[ "$RC" -eq 2 ] || bad "after --, a word is a rule: exit status $RC"
unchanged "after --"

printf 'not a rule at all\n' >"$CONF"
cp "$CONF" "$T/before"
run allow 10.20.1.5:8443
refused "a rules file it can't read"
unchanged "a rules file it can't read"

# If the rules won't load, the file stays as it was, and the old rules go back
rules "$START"
cp "$CONF" "$T/before"
APPLY_RC=1
run allow 10.20.1.5:8443
APPLY_RC=0
refused "rules that won't load"
says "Restoring the previous rules"
unchanged "rules that won't load"

# --- The notes ---
rules 'block-network 10.0.0.0/8 private network\n'
run block 203.0.113.0/24
says "sb-agent can still reach the host or other VMs"
says "no IPv6 networks are blocked"

rules "$START"
run allow 10.20.1.5:8443
if grep -q "sb-agent can still reach the host" "$T/out"; then bad "allow gave block's note"; fi

[ "$FAILED" -eq 0 ] && echo "firewall changes: ok"
exit "$FAILED"
