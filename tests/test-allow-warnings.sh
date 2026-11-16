#!/bin/bash
# setup.sh's --allow warnings (fw_check_allow in host/common/agent-firewall.sh): an allowed network
# that covers blocked ones opens them, and an allowed port across a blocked network is open on every
# device there, the router's admin page included. One address and port gets neither warning.
#
# Nothing here creates a VM or changes the host. It loads setup.sh's libraries, which only define
# functions, without calling main.

# The libraries, which ShellCheck doesn't follow here, read these variables
# shellcheck disable=SC2034

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"

# check LINE: runs fw_check_allow on the rules-file LINE, given as --allow SHOWN, over the usual
# blocks, and leaves its warnings in $T/out
check() {
    FW_RULES=("block-network 192.168.0.0/16 private network" "block-network 10.0.0.0/8 private network")
    FW_DETECTED=("block-network 203.0.113.7 public IPv4 of this network (detected at setup)")
    FW_OPENED="" FW_PART="" WARNINGS=()
    fw_check_allow "$1" "--allow $2"
    : >"$T/out"
    [ ${#WARNINGS[@]} -eq 0 ] || printf '%s\n' "${WARNINGS[@]}" >"$T/out"
}
says() { grep -qF -- "$1" "$T/out" || bad "$2: no \"$1\" in: $(cat "$T/out")"; }

check "allow 192.168.0.0/16 443 tcp" 192.168.0.0/16:443
says "--allow 192.168.0.0/16:443 opens port 443/tcp on every device in networks sb-agent's firewall blocks, such as your router's admin page: 192.168.0.0/16." \
    "a port across a blocked network"
[ -z "$FW_OPENED" ] || bad "a port allow was listed as opening a whole network: $FW_OPENED"

check "allow 203.0.113.7 80 tcp" 203.0.113.7:80
says "--allow 203.0.113.7:80 opens port 80/tcp on 203.0.113.7, which sb-agent's firewall blocks." \
    "a port on this network's public address, which detect blocks"
grep -q "every device" "$T/out" && bad "a port on one blocked address was called open on every device: $(cat "$T/out")"

# The NAT64 form of an IPv4 block counts too, as agent-net blocks it
check "allow 64:ff9b:: 443 tcp" "[64:ff9b::]:443"
[ ! -s "$T/out" ] || bad "a port on one NAT64 address no block holds got a warning: $(cat "$T/out")"
check "allow-network 64:ff9b::/96" 64:ff9b::/96
says "can reach these: 192.168.0.0/16, 10.0.0.0/8, 203.0.113.7." "an allow of NAT64's whole prefix"
check "allow 64:ff9b::cb00:7107 443 tcp" "[64:ff9b::cb00:7107]:443"
says "opens port 443/tcp on 203.0.113.7, which sb-agent's firewall blocks." "a port on the NAT64 form of the public address"

# Part of a blocked network, such as the LAN /24 the router is in: a note in the summary, no warning
check "allow-network 192.168.1.0/24" 192.168.1.0/24
[ ! -s "$T/out" ] || bad "part of a blocked network got a warning: $(cat "$T/out")"
[ "$(fw_part_note "allow-network 192.168.1.0/24 setup --allow")" = " (part of 192.168.0.0/16: your router too, if it's in this range)" ] ||
    bad "part of a blocked network got no note: '$(fw_part_note "allow-network 192.168.1.0/24 setup --allow")' ($FW_PART)"
[ -z "$(fw_part_note "allow 192.168.2.5 443 tcp setup --allow")" ] || bad "another allow got the note"

# A network in both the rules and the detected list, allowed: its rule goes once, and the detected
# copy is noted as opened, not left as blocked
FW_RULES=("block-network 203.0.113.7 yours" "block-network 10.0.0.0/8 private network")
FW_DETECTED=("block-network 203.0.113.7 public IPv4 of this network (detected at setup)")
FW_OPENED="" FW_PART="" WARNINGS=()
fw_check_allow "allow-network 203.0.113.7" "--allow 203.0.113.7"
[ "$(printf '%s\n' "${FW_RULES[@]}")" = "block-network 10.0.0.0/8 private network" ] ||
    bad "allowing a network blocked twice left these rules: $(printf '%s; ' "${FW_RULES[@]}")"
[ "$FW_OPENED" = $'203.0.113.7\t--allow 203.0.113.7\n' ] || bad "the detected copy wasn't noted as opened: '$FW_OPENED'"

check "allow 192.168.1.10 443 tcp" 192.168.1.10:443
[ ! -s "$T/out" ] || bad "a port on one address got a warning: $(cat "$T/out")"

check "allow-network 10.0.0.0/7" 10.0.0.0/7
says "covers networks sb-agent's firewall blocks, and allowed networks win over blocked ones, so sb-agent can reach these: 10.0.0.0/8." \
    "a network across a blocked one"

[ "$FAILED" -eq 0 ] && echo "setup.sh's --allow warnings: ok"
exit "$FAILED"
