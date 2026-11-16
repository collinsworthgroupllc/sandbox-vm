#!/bin/bash
# Tests the rules agent-net generates for sb-agent's firewall (rules_for and agent_uids in vm/agent-net):
# which rules there are, in what order, and for which users. Order is most of what makes them right:
# iptables stops at the first rule that matches.
#
# Sources the real agent-net for its functions, with iptables stubbed, so nothing is loaded and no
# real firewall is touched. It reads and writes files only in a temp folder (SB_AGENT_NET_TEST_ROOT).

# agent-net, which ShellCheck doesn't follow here, reads these variables and calls these stubs
# shellcheck disable=SC2034,SC2154,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/needs-vm-bash.sh
. "$REPO_DIR/tests/needs-vm-bash.sh"

SB_AGENT_NET_TEST_ROOT="$T"
# shellcheck source=/dev/null
. "$REPO_DIR/vm/agent-net"
# agent-net sets these, and this test checks failures itself
set +e +o pipefail

# What "iptables -S OUTPUT" prints: what's in OUTPUT now
CURRENT=""
iptables() { printf '%s\n' "$CURRENT"; }
ip6tables() { printf '%s\n' "$CURRENT"; }

AGENT_UIDS=(1001 100000-165535)
NETWORKS=(10.0.0.0/8 192.168.0.0/16 fc00::/7)
ALLOW_NETS=(10.20.0.0/16 fd00:1::/48)
ALLOWS=("10.1.1.1 8443 tcp" "fd00::5 8443 udp")
BLOCKS=("127.0.0.0/8 5432 tcp" "::1 5432 tcp")

generate() {
    rules_for 4 >"$T/v4"
    rules_for 6 >"$T/v6"
}

# hasnt FILE TEXT: FILE doesn't have this anywhere
hasnt() { if grep -qF -- "$2" "$T/$1"; then bad "$1 rules: shouldn't have: $2"; fi; }
# before FILE FIRST SECOND: lines with these texts are there, with the first above the second
before() {
    local a b
    a="$(grep -nF -- "$2" "$T/$1" | head -n 1 | cut -d: -f1)"
    b="$(grep -nF -- "$3" "$T/$1" | head -n 1 | cut -d: -f1)"
    if [ -z "$a" ] || [ -z "$b" ] || [ "$a" -ge "$b" ]; then
        bad "$1 rules: wanted \"$2\" before \"$3\""
    fi
}

generate

# --- The file as a whole ---
for f in v4 v6; do
    [ "$(head -n 1 "$T/$f")" = "*filter" ] || bad "$f rules don't start with *filter"
    [ "$(tail -n 1 "$T/$f")" = "COMMIT" ] || bad "$f rules don't end with COMMIT"
    # RETURN leaves a packet to the rest of OUTPUT, such as ufw; ACCEPT would skip it
    hasnt "$f" ACCEPT
done

# --- Who the rules apply to ---
for f in v4 v6; do
    grep -qxF -- "-A $OUT_CHAIN -m owner --uid-owner 1001 -j $RULES_CHAIN" "$T/$f" ||
        bad "$f rules don't cover sb-agent's UID"
    grep -qxF -- "-A $OUT_CHAIN -m owner --uid-owner 100000-165535 -j $RULES_CHAIN" "$T/$f" ||
        bad "$f rules don't cover its containers' UIDs"
done

# --- Each family gets its own addresses, and its own way to refuse ---
grep -qxF -- "-A $RULES_CHAIN -d 10.0.0.0/8 -j $REJECT_CHAIN" "$T/v4" || bad "10.0.0.0/8 isn't blocked"
grep -qxF -- "-A $RULES_CHAIN -d fc00::/7 -j $REJECT_CHAIN" "$T/v6" || bad "fc00::/7 isn't blocked"
hasnt v6 10.0.0.0/8
hasnt v4 fc00::/7
hasnt v6 "-p tcp --dport 8443"
hasnt v4 "fd00::5"
grep -qxF -- "-A $REJECT_CHAIN -j REJECT --reject-with icmp-admin-prohibited" "$T/v4" || bad "wrong IPv4 reject"
grep -qxF -- "-A $REJECT_CHAIN -j REJECT --reject-with icmp6-adm-prohibited" "$T/v6" || bad "wrong IPv6 reject"

# --- The order ---
before v4 "-d 127.0.0.0/8 -p tcp --dport 5432 -j $REJECT_CHAIN" "-o lo -j RETURN"     # a blocked port wins, even within the VM
before v6 "-d ::1 -p tcp --dport 5432 -j $REJECT_CHAIN" "-o lo -j RETURN"
before v4 "-o lo -j RETURN" "-d 10.20.0.0/16 -j RETURN"
before v4 "-d 10.20.0.0/16 -j RETURN" "-d 10.0.0.0/8 -j $REJECT_CHAIN"                # an exception wins over its network
before v4 "-d 10.1.1.1 -p tcp --dport 8443 -j RETURN" "-d 10.0.0.0/8 -j $REJECT_CHAIN"
before v6 "-d fd00:1::/48 -j RETURN" "-d fc00::/7 -j $REJECT_CHAIN"
before v6 "-d fd00::5 -p udp --dport 8443 -j RETURN" "-d fc00::/7 -j $REJECT_CHAIN"
before v4 "-d 10.1.1.1 -p tcp --dport 8443 -j RETURN" "--dst-type MULTICAST -j DROP"  # an allow can let some multicast through
before v4 "--dst-type BROADCAST -j DROP" "-d 10.0.0.0/8 -j $REJECT_CHAIN"
before v4 "--dst-type MULTICAST -j DROP" "-d 10.0.0.0/8 -j $REJECT_CHAIN"
before v6 "-d ff00::/8 -j DROP" "-d fc00::/7 -j $REJECT_CHAIN"
before v4 "-m limit" "-j REJECT --reject-with"                                         # logged, then refused

# Only replies get through: sb-agent's own connections are checked packet by packet
grep -qF -- "-m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j RETURN" "$T/v4" ||
    bad "the established-connections rule doesn't stick to replies"

# --- With nothing blocked, multicast isn't dropped either ---
NETWORKS=()
generate
hasnt v4 "--dst-type MULTICAST"
hasnt v6 "ff00::/8"
NETWORKS=(10.0.0.0/8 192.168.0.0/16 fc00::/7)

# --- The jump to our chain has to be OUTPUT's first rule: it must come before ufw's ---
jumps() {
    CURRENT="$1"
    generate
    [ "$(grep -cxF -- "-D OUTPUT -j $OUT_CHAIN" "$T/v4")" -eq "$2" ] || bad "jump: wrong number of deletes for: $1"
    [ "$(grep -cxF -- "-I OUTPUT 1 -j $OUT_CHAIN" "$T/v4")" -eq "$3" ] || bad "jump: wrong number of inserts for: $1"
}
jumps "" 0 1
jumps "-A OUTPUT -j $OUT_CHAIN" 0 0
jumps "$(printf -- '-A OUTPUT -j ufw-before-output\n-A OUTPUT -j %s' "$OUT_CHAIN")" 1 1
jumps "$(printf -- '-A OUTPUT -j %s\n-A OUTPUT -j %s' "$OUT_CHAIN" "$OUT_CHAIN")" 2 1
CURRENT=""

# --- agent_uids: sb-agent, and its subordinate UIDs from /etc/subuid ---
id() { echo 1001; }
mkdir -p "$(dirname "$SUBUID")"
cat >"$SUBUID" <<EOF
sb-admin:165536:65536
sb-agent:100000:65536
1001:300000:10
sb-agent:bad:65536
sb-agent:400000:0
sb-agent:500000:
EOF
agent_uids
[ "${AGENT_UIDS[*]}" = "1001 100000-165535 300000-300009" ] ||
    bad "agent_uids: wanted sb-agent's ranges only, got: ${AGENT_UIDS[*]}"

rm -f "$SUBUID"
agent_uids
[ "${AGENT_UIDS[*]}" = "1001" ] || bad "agent_uids without /etc/subuid: got: ${AGENT_UIDS[*]}"

# detect's lookups and setup.sh's are the same list: the host's files don't reach the VM, so each
# needs its own copy
host_urls="$(sed -n 's/^PUBLIC_IP_URLS=(\(.*\))$/\1/p' "$REPO_DIR/host/common.sh")"
[ -n "$host_urls" ] && [ "$host_urls" = "${PUBLIC_IP_URLS[*]}" ] ||
    bad "PUBLIC_IP_URLS differs: host/common.sh has '$host_urls', agent-net has '${PUBLIC_IP_URLS[*]}'"

# --- IPv4 blocks through NAT64: each one's form under 64:ff9b::/96 is in the IPv6 rules ---
nat64() {   # nat64 ADDRESS WANT: nat64_form gives WANT ("-" for refused)
    local got
    got="$(nat64_form "$1")" || got=-
    [ "$got" = "$2" ] || bad "nat64_form $1 gave $got, not $2"
}
nat64 203.0.113.7 64:ff9b::cb00:7107/128
nat64 203.0.113.0/24 64:ff9b::cb00:7100/120
nat64 203.0.113.7/24 64:ff9b::cb00:7100/120     # host bits cleared
nat64 10.0.0.0/8 64:ff9b::a00:0/104
nat64 0.0.0.0/0 64:ff9b::0:0/96
nat64 010.000.000.001 64:ff9b::a00:1/128        # read as decimal, not octal
nat64 256.0.0.1 -
nat64 10.0.0.0/33 -
nat64 fd00::5 -
nat64 10.0.0 -
NETWORKS=(10.0.0.0/8 198.51.100.0/24 fc00::/7 64:ff9b::a00:0/104)
BLOCKS=("203.0.113.7 443 tcp" "::1 5432 tcp")
generate
grep -qxF -- "-A sb-agent-rules -d 64:ff9b::c633:6400/120 -j sb-agent-reject" "$T/v6" ||
    bad "v6 rules: an IPv4 network isn't blocked through NAT64"
grep -qxF -- "-A sb-agent-rules -d 64:ff9b::cb00:7107/128 -p tcp --dport 443 -j sb-agent-reject" "$T/v6" ||
    bad "v6 rules: an IPv4 port block isn't blocked through NAT64"
[ "$(grep -cF -- "-d 64:ff9b::a00:0/104 " "$T/v6")" -eq 1 ] ||
    bad "v6 rules: a NAT64 form the private networks already have is written twice"
hasnt v4 "64:ff9b"
before v6 "-d 64:ff9b::cb00:7107/128 -p tcp --dport 443" "-o lo -j RETURN"

[ "$FAILED" -eq 0 ] && echo "firewall rules: ok"
exit "$FAILED"
