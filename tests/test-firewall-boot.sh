#!/bin/bash
# Tests what's left of sb-agent's firewall when its rules can't load at boot (apply --boot in
# vm/agent-net): what each IP family ends up with, for each way that can fail, as docs/firewall.md
# says, and that a change one family refuses goes back in both.
#
# Sources the real agent-net for its functions, with SB_AGENT_NET_TEST_ROOT pointing at a temp folder.
# Only what reaches the real system is stubbed: iptables, what loads the rules, and systemctl and what
# sets up the services, which nothing here should reach: as a normal user, that asks for your password.
# Reading the rules files and writing the rules are the real code. It refuses to run as root, so even
# a stub that went missing couldn't change this machine's firewall.

# agent-net, which ShellCheck doesn't follow here, reads these variables and calls these stubs; some
# patterns hold a literal $
# shellcheck disable=SC2016,SC2034,SC2154,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
if [ "$(id -u)" -eq 0 ]; then
    echo "skipped: this test doesn't run as root, so it can't touch a real firewall"
    exit 77
fi
# shellcheck source=tests/needs-vm-bash.sh
. "$REPO_DIR/tests/needs-vm-bash.sh"

SB_AGENT_NET_TEST_ROOT="$T"
SB_AGENT_NET_TEST_AGENT="$(id -un)"
# shellcheck source=/dev/null
. "$REPO_DIR/vm/agent-net"
# agent-net sets these, and this test checks failures itself
set +e +o pipefail

# What reaches the real system. These first three should never run: they're noted (unexpected, in
# tests/lib.sh), as subshells can't report a failure themselves. restore keeps what it loaded for
# each family, and refuses its first REFUSE4 or REFUSE6 tries.
systemctl() { unexpected systemctl "$@"; }
ensure_installed() { unexpected ensure_installed; }
start_service_if_inactive() { unexpected start_service_if_inactive; }
iptables() { :; }
ip6tables() { :; }
restore() {
    local input tries
    input="$(cat)"
    tries=$(($(cat "$T/tries$1") + 1))
    echo "$tries" >"$T/tries$1"
    [ "$tries" -gt "$2" ] || return 1
    printf '%s\n' "$input" >"$T/loaded$1"
}
iptables-restore() { restore 4 "$REFUSE4"; }
ip6tables-restore() { restore 6 "$REFUSE6"; }

mkdir -p "$(dirname "$CONF")" "$(dirname "$DETECTED")" "$T/proc/net"
: >"$T/proc/net/if_inet6"

# These lines show which rules got loaded (see loaded, below). Only the rules have the allow lines.
# Only the rules and the fallback, which keeps the lines it can read, have the "yours" networks.
# Both must also have the blocked ports: a database in the VM, which loopback would otherwise reach.
RULES='block-network 10.0.0.0/8 private network
block-network fc00::/7 private IPv6 networks
block-network 203.0.113.0/24 yours
block-network 2001:db8::/48 yours
allow 10.20.1.5 8443 tcp
allow fd00::5 8443 tcp
block 127.0.0.0/8 5432 tcp database
block ::1 5432 tcp database'

# blocks_port FAMILY: succeeds if the database's port is blocked for family 4 or 6
blocks_port() { grep -qE -- '-d (127\.0\.0\.0/8|::1) -p tcp --dport 5432 -j ' "$T/loaded$1" 2>/dev/null; }

# Prints which rules are loaded for family 4 or 6: rules, fallback, private, none or empty
loaded() {
    local file="$T/loaded$1"
    if [ ! -f "$file" ]; then
        echo none
    elif grep -q ' --dport 8443 -j RETURN' "$file"; then
        echo rules
    elif grep -qE -- '-d (203\.0\.113\.0/24|2001:db8::/48) ' "$file"; then
        echo fallback
    elif grep -qE -- '-d (10\.0\.0\.0/8|fc00::/7) ' "$file"; then
        echo private
    else
        echo empty
    fi
}

# refuse FOUR SIX: the next load refuses the first so many tries for each family
refuse() {
    REFUSE4="$1"; REFUSE6="$2"
    rm -f "$T/loaded4" "$T/loaded6"
    echo 0 >"$T/tries4"
    echo 0 >"$T/tries6"
}

# boot FOUR SIX: boots with that many refused tries. The exceptions already set are there to show
# that the fallback drops them.
boot() {
    refuse "$1" "$2"
    (
        set -euo pipefail
        ALLOWS=("10.20.1.5 8443 tcp" "fd00::5 8443 tcp")
        apply_main --boot
    ) >"$T/out" 2>&1
    RC=$?
}

# ends NAME RC FOUR SIX: how it ended, and which rules are loaded for each family
ends() {
    local four six
    four="$(loaded 4)"; six="$(loaded 6)"
    if [ "$RC" -eq "$2" ] && [ "$four" = "$3" ] && [ "$six" = "$4" ]; then
        echo "pass: $1"
    else
        bad "$1: exit status $RC, IPv4 $four, IPv6 $six; wanted $2, $3, $4: $(head -n 3 "$T/out" | cut -c1-140)"
    fi
}

says() { grep -qF -- "$1" "$T/out" || bad "no \"$1\" in: $(head -n 3 "$T/out" | cut -c1-140)"; }

echo "$RULES" >"$CONF"
[ ! -e "$DETECTED" ] || bad "the first boot here must have no detected.conf"
boot 0 0
ends "rules that load, with no detected.conf (that isn't an error)" 0 rules rules
if ! blocks_port 4 || ! blocks_port 6; then bad "the rules don't block the database's port"; fi

# --- A rules file it can't read ---
echo 'not a rule at all' >>"$CONF"
boot 0 0
ends "a line it can't read" 1 fallback fallback
# The fallback blocks what it can read through NAT64 too: 203.0.113.0/24 and the database's port
grep -qF -- "-d 64:ff9b::cb00:7100/120 -j " "$T/loaded6" || bad "the fallback doesn't block an IPv4 network through NAT64"
grep -qF -- "-d 64:ff9b::7f00:0/104 -p tcp --dport 5432 " "$T/loaded6" || bad "the fallback doesn't block an IPv4 port through NAT64"
if ! blocks_port 4 || ! blocks_port 6; then bad "the fallback dropped the blocked ports"; fi
# Block lines it can't trust are left out, not passed to iptables
printf '%s\n' 'block 127.0.0.1 99999 tcp' 'block 127.0.0.1 22 icmp' 'block 127.0.0.1 0 tcp' \
    'block 127.0.0.1;x 22 tcp' 'block 127.0.0.1 05433 udp' >>"$CONF"
boot 0 0
ends "odd block lines" 1 fallback fallback
grep -qE -- '--dport (99999|0) |-p icmp|;x' "$T/loaded4" && bad "the fallback passed on a block line it should have left out"
grep -qE -- '-d 127\.0\.0\.1 -p udp --dport 5433 -j ' "$T/loaded4" || bad "the fallback dropped a port written with a leading 0"
# An address netrule.py refuses is left out, not passed on: iptables would refuse the whole set
echo 'block-network 203.0.113.700 a typo' >>"$CONF"
boot 0 0
ends "a bad address" 1 fallback fallback
grep -qF '203.0.113.700' "$T/loaded4" && bad "the fallback passed on an address netrule.py refuses"
# netrule.py takes the protocol in capitals, so the fallback does too
echo 'block 127.0.0.1 5434 TCP' >>"$CONF"
boot 0 0
ends "a protocol in capitals" 1 fallback fallback
grep -qE -- '-d 127\.0\.0\.1 -p tcp --dport 5434 -j ' "$T/loaded4" || bad "the fallback dropped a block with TCP in capitals"
rm "$CONF"
boot 0 0
ends "no rules file" 1 private private

# What detect found is kept too
echo 'not a rule at all' >"$CONF"
echo 'block-network 198.51.100.0/24 this network' >"$DETECTED"
boot 0 0
ends "a detected network" 1 private private
grep -q -- '-d 198\.51\.100\.0/24 ' "$T/loaded4" || bad "the fallback dropped what detect found"
rm "$DETECTED"

# --- Rules iptables or ip6tables won't load ---
echo "$RULES" >"$CONF"
boot 0 1
ends "IPv6 refuses the rules, but takes the fallback" 1 fallback fallback
boot 1 0
ends "IPv4 refuses the rules, but takes the fallback" 1 fallback fallback
# Only the family that refused the fallback goes down to the private networks: IPv4 keeps its blocks,
# such as this network's public address and the database's port
boot 0 2
ends "IPv6 takes only the private networks, and IPv4 keeps the fallback" 1 fallback private
says "trying again with only the private networks, for IPv6"
blocks_port 6 && bad "the retry with only the private networks kept the blocked ports"
blocks_port 4 || bad "the IPv6 retry dropped IPv4's blocked ports"
# status then says only the private networks are blocked for IPv6; the next load that works says
# otherwise
[ -e "$PRIVATE_ONLY" ] || bad "the retry with only the private networks didn't say so for status"
case "$(fallback_blocked)" in *"for IPv4 also"*"(ip6tables refused those)") ;; *) bad "status after the IPv6 retry says: $(fallback_blocked)" ;; esac
boot 2 0
ends "IPv4 takes only the private networks, and IPv6 keeps the fallback" 1 private fallback
case "$(fallback_blocked)" in *"for IPv6 also"*"(iptables refused those)") ;; *) bad "status after the IPv4 retry says: $(fallback_blocked)" ;; esac
boot 2 2
ends "both take only the private networks" 1 private private
says "for IPv4 and IPv6"
case "$(fallback_blocked)" in "only the private networks"*) ;; *) bad "status after both retries says: $(fallback_blocked)" ;; esac
# A note it can't read gives the cautious text, and no error of the shell's
cp "$PRIVATE_ONLY" "$T/note.kept" && chmod 000 "$PRIVATE_ONLY"
out="$(fallback_blocked 2>&1)"
case "$out" in "only the private networks"*) ;; *) bad "an unreadable private-only note gave: $out" ;; esac
rm -f "$PRIVATE_ONLY" && mv "$T/note.kept" "$PRIVATE_ONLY"
# A load that fails keeps that note: only the private networks are still blocked
refuse 0 9
(set -euo pipefail; apply_rules) >"$T/out" 2>&1
[ -e "$PRIVATE_ONLY" ] || bad "a load that failed removed the note that only the private networks are blocked"
boot 0 1
[ ! -e "$PRIVATE_ONLY" ] || bad "a load that took the fallback still says only the private networks are blocked"
boot 0 9
ends "IPv6 can't load anything" 1 fallback none
says "ip6tables-restore couldn't load the rules"
boot 9 0
ends "IPv4 can't load anything, and IPv6 still can" 1 none fallback
says "iptables-restore couldn't load the rules"
boot 9 9
ends "neither can load anything" 1 none none

# --- IPv6 turned off in the VM isn't a failure ---
rm "$T/proc/net/if_inet6"
boot 0 9
ends "no IPv6" 0 rules none
: >"$T/proc/net/if_inet6"

# --- No iptables at all: PATH first, so that the real one can't run ---
refuse 0 0
(
    # shellcheck disable=SC2123  # this is the point: nothing can be found
    PATH=/nonexistent
    unset -f iptables-restore ip6tables-restore
    set -euo pipefail
    apply_main --boot
) >"$T/out" 2>&1
RC=$?
ends "no iptables" 1 none none
says "iptables isn't installed"

# --- allow, block and remove load the same way: a change one family refuses, after the other ---
# --- took it, goes back in both ---
refuse 1 0
(
    set -euo pipefail
    read_config
    read_detected
    C_KIND+=(allow); C_ADDR+=(fd00::9); C_PORT+=(9999); C_PROTO+=(tcp); C_LABEL+=("")
    commit_changes
) >"$T/out" 2>&1
RC=$?
ends "a change IPv4 refuses" 1 rules rules
says "Restoring the previous rules"
if grep -q 'dport 9999' "$T/loaded6"; then bad "IPv6 kept the change IPv4 refused"; fi

no_unexpected

# --- Every test that loads agent-net checks the bash version first ---
for t in "$REPO_DIR"/tests/test-*.sh; do
    load="$(grep -n -m1 -E '^\. "\$REPO_DIR/vm/agent-net"' "$t" | cut -d: -f1)"
    [ -n "$load" ] || continue
    guard="$(grep -n -m1 -E '^\. "\$REPO_DIR/tests/needs-vm-bash.sh"' "$t" | cut -d: -f1)"
    if [ -z "$guard" ] || [ "$guard" -ge "$load" ]; then
        bad "${t##*/} loads agent-net without tests/needs-vm-bash.sh first, so it would fail on a Mac's bash"
    fi
done
out="$(SB_TEST_BASH_MAJOR=3 bash -c '. "$1"; echo went on' _ "$REPO_DIR/tests/needs-vm-bash.sh")"; rc=$?
if [ "$rc" -ne 77 ] || [[ "$out" != skipped:* ]]; then
    bad "the bash guard doesn't skip on bash 3 (exit $rc: $out)"
fi
out="$(SB_TEST_BASH_MAJOR=5 bash -c '. "$1"; echo went on' _ "$REPO_DIR/tests/needs-vm-bash.sh")"
[ "$out" = "went on" ] || bad "the bash guard stops on bash 5: $out"

[ "$FAILED" -eq 0 ] && echo "firewall at boot: ok"
exit "$FAILED"
