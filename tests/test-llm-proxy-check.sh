#!/bin/bash
# verify-vm's checks that the LLM proxy refuses what it should: a path that isn't a provider's API
# (404), a request addressed to another host name (421) and a web page from outside the VM (403).
# Then its checks that sb-agent can't read the keys: it isn't in the proxy's group, it can't open
# the keys' folder, and only root and the proxy can read the keys. And its check of where core
# dumps go, as a dump of the proxy would hold the keys.
#
# verify-vm belongs in the VM, so this copies out only those functions and runs them with curl
# replaced by a shell function that answers as a proxy would, and the other commands they run
# replaced too, and core_pattern read from a temp file. Nothing is sent.

# The copied-out functions, which ShellCheck doesn't follow, call these and read these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"

for name in proxy_code check_proxy_answers in_list check_llm_proxy check_core_dumps check_proxy_unit wholly_allowed rules; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$VERIFY")"
    if [ -z "$fn" ]; then
        bad "verify-vm has no $name"
    else
        # Only defines the function: nothing else in verify-vm is copied. The keys' folder is in
        # a temp folder, in place of /etc/sb-llm-proxy.
        eval "${fn//\/etc\/sb-llm-proxy/$T/sb-llm-proxy}"
    fi
done
if [ "$FAILED" -ne 0 ]; then
    exit 1
fi

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; }
warn() { echo "WARN: $1"; }

# curl answers as a proxy that refuses what PROXY lists (host, origin), and logs its arguments.
# PROXY=down: nothing listens, so curl prints 000 and fails, as it does then.
curl() {
    local arg code=404
    printf '%s\n' "$*" >>"$T/calls"
    [ "$PROXY" != down ] || { printf '000'; return 7; }
    for arg in "$@"; do
        case "$arg" in
            Host:*) case "$PROXY" in *host*) code=421 ;; *) code=404 ;; esac ;;
            Origin:*) case "$PROXY" in *origin*) code=403 ;; *) code=404 ;; esac ;;
        esac
    done
    printf '%s' "$code"
}

# expect KIND FAILS WANT...: with the stand-in refusing what KIND lists, check_proxy_answers prints
# FAILS FAIL lines, and each WANT
expect() {
    local kind="$1" fails="$2" out want
    shift 2
    out="$(PROXY="$kind" check_proxy_answers)"
    [ "$(grep -c '^FAIL' <<<"$out")" = "$fails" ] || bad "proxy '$kind': expected $fails FAIL lines, got: $out"
    for want in "$@"; do
        grep -qF -- "$want" <<<"$out" || bad "proxy '$kind': no '$want' in: $out"
    done
}

: >"$T/calls"
expect "host origin" 0 "PASS: it answers" "PASS: it refuses requests addressed to another host name" \
    "PASS: it refuses web pages from outside the VM"
expect "origin" 1 "FAIL: a request addressed to another host name got 404, not 421"
expect "host" 1 "FAIL: a request from a web page outside the VM got 404, not 403"
expect down 3 "FAIL: it answered nothing where it should say 404" \
    "got nothing, not 421" "got nothing, not 403"

# Every request goes to the proxy, asks for / (never a provider's API) and gives up after 5 seconds
grep -v -- '--max-time 5 .*http://127\.0\.0\.1:4141/$' "$T/calls" | grep . &&
    bad "a check asked for something other than the proxy's /, or without a time limit"
[ "$(wc -l <"$T/calls")" -eq 12 ] || bad "expected 12 requests, got $(wc -l <"$T/calls")"

# --- Only root and the proxy can read the keys ---
# The proxy runs and listens where it should, and its answers are checked above. sb-agent's groups
# are AGENT_GROUPS. The keys' folder is a real one, and its mode says what sb-agent (here, this
# account, which owns it) can do. As root (sudo), find prints LOOSE, the files that aren't
# root:sb-llm-proxy and closed to others, and exits with FIND_RC.
KEYS="$T/sb-llm-proxy/keys"
mkdir -p "$KEYS"
chmod 000 "$KEYS"
CORE_PATTERN="$T/core_pattern"
printf 'core\n' >"$CORE_PATTERN"
warn() { echo "WARN: $1"; }
skip() { echo "SKIP: $1"; }
section() { :; }
check_proxy_answers() { :; }
# The proxy's unit as systemctl show gives it; UNIT_DROP takes one setting out. UNIT_ALLOW is the
# unit's IPAddressAllow, SLICE_ALLOW system.slice's. agent-net blocks 199.241.26.56 (detected).
PRIVATE_NETWORKS=(10.0.0.0/8 100.64.0.0/10 192.168.0.0/16 fc00::/7)
NETWORK_MODE=bridged VM_CONF=/etc/sb-vm.conf
NET_CONF="$T/sb-agent-net.conf" NET_DETECTED="$T/detected.conf"
printf '%s\r\n' 'block-network 10.0.0.0/8 private network' 'block-network 203.0.113.0/24 yours' >"$NET_CONF"
echo 'block-network 199.241.26.56 public IPv4 of this network (detected at setup)' >"$NET_DETECTED"
UNIT_DROP="" UNIT_ALLOW="" SLICE_ALLOW=""
systemctl() {
    local deny
    case "$1 $*" in
      is-enabled*) echo masked ;;
      *"-p Slice --value"*) echo system.slice ;;
      *"IPAddressAllow --value -- system.slice"*) echo "$SLICE_ALLOW" ;;
      *"IPAddressAllow --value -- -.slice"*) echo "" ;;
      *"IPAddressAllow --value"*) echo "$UNIT_ALLOW" ;;
      *"IPAddressDeny --value"*) deny="64:ff9b::c612:0/111 10.0.0.0/8 100.64.0.0/10 192.168.0.0/16 199.241.26.56/32 64:ff9b::c7f1:1a38/128 203.0.113.0/24 64:ff9b::cb00:7100/120 fc00::/7"
                                 echo "${deny/"$UNIT_DROP"/}" ;;
      show*) printf '%s\n' User=sb-llm-proxy PrivateDevices=yes ProtectSystem=strict ProtectHome=yes NoNewPrivileges=yes LimitCORE=0 |
                 { if [ -n "$UNIT_DROP" ]; then grep -vxF "$UNIT_DROP"; else cat; fi; } ;;
    esac
}
ss() { echo "LISTEN 0 511 127.0.0.1:4141 0.0.0.0:*"; }
id() { [ "$*" = "-nG sb-agent" ] && echo "$AGENT_GROUPS"; }
sudo() {
    [ "$SUDO_OK" = true ] || return 1
    case "$*" in
        "-n true") ;;
        "-n find $KEYS ( ! -user root -o ! -group sb-llm-proxy -o -perm /o=rwx )")
            printf '%s' "$LOOSE"
            return "$FIND_RC" ;;
        *) unexpected "sudo $*" ;;
    esac
}
# says WANT TEXT: check_llm_proxy prints a line that starts with WANT and contains TEXT
# A WARN must come without a FAIL: each kind of allow prints its own line, so one could hide in another
says() {
    local out
    out="$(check_llm_proxy)"
    grep -- "^$1: " <<< "$out" | grep -qF -- "$2" || bad "wanted $1 with \"$2\", got: $out"
    if [ "$1" = WARN ] && grep -q '^FAIL: ' <<< "$out"; then bad "wanted only a warning with \"$2\", got a FAIL too: $out"; fi
}
AGENT_GROUPS="sb-agent kvm" SUDO_OK=true LOOSE="" FIND_RC=0
ME=sb-agent
says PASS "sb-agent isn't in the sb-llm-proxy group"
says PASS "sb-agent can't open the keys' folder"
if check_llm_proxy | grep -q '^FAIL'; then bad "a good proxy setup failed: $(check_llm_proxy)"; fi
says PASS "the proxy runs in its sandbox"
for UNIT_DROP in PrivateDevices=yes LimitCORE=0 User=sb-llm-proxy 192.168.0.0/16 199.241.26.56/32 64:ff9b::c7f1:1a38/128 203.0.113.0/24; do
    says FAIL "the proxy's service lacks"
done
UNIT_DROP=""
# An allow wins over the blocks: one address is named, a LAN-sized one warns, the gateway (the
# router, bridged) or a whole private network or any fails
ip() { case "$*" in "-6 "*) echo "default via fe80::1 dev enp1s0 proto ra" ;; *) echo "default via 192.168.1.1 dev enp1s0 proto dhcp" ;; esac; }
UNIT_ALLOW="10.1.2.3/32"
says PASS "no private networks but what IPAddressAllow opens: 10.1.2.3/32"
for UNIT_ALLOW in any 10.0.0.0/8 "10.1.2.3/32 192.168.0.0/16" 0.0.0.0/0; do
    says FAIL "opens whole private networks to it"
done
for UNIT_ALLOW in 192.168.1.0/24 192.168.1.1/32; do
    says FAIL "opens this VM's gateway, 192.168.1.1, to it"
done
# The router through NAT64 is the router too, with NAT as well: it isn't this host
for NETWORK_MODE in bridged nat; do
    UNIT_ALLOW="64:ff9b::c0a8:101"
    says FAIL "opens this VM's gateway, 192.168.1.1, in its NAT64 form"
done
# With NAT, a range with the gateway in it isn't only this host
NETWORK_MODE=nat UNIT_ALLOW="192.168.1.0/24"
says WARN "opens a range with this VM's gateway, 192.168.1.1, in it (192.168.1.0/24)"
# Two allows of two kinds: each gets its line, so the "fine" one doesn't hide the wide one
NETWORK_MODE=nat UNIT_ALLOW="192.168.1.1/32 10.20.0.0/16"
says WARN "with NAT that's this host. Fine"
says WARN "opens private networks wider than one address to it (10.20.0.0/16)"
# With no network mode on record, the gateway may be the router: a failure
NETWORK_MODE="" UNIT_ALLOW="192.168.1.1/32"
says FAIL "doesn't say whether the VM uses NAT or bridged networking"
NETWORK_MODE=bridged
# The IPv6 gateway too, and with NAT the gateway is this host: a warning, not a failure
UNIT_ALLOW="fe80::1"
says FAIL "opens this VM's gateway, fe80::1, to it"
NETWORK_MODE=nat UNIT_ALLOW="192.168.1.1/32"
says WARN "with NAT that's this host"
NETWORK_MODE=bridged
for UNIT_ALLOW in 10.20.0.0/16 100.64.0.0/16; do
    says WARN "opens private networks wider than one address to it ($UNIT_ALLOW)"
done
# A network detect found, such as the router's public address, fails; one you block only warns, as
# the docs give it for a provider's API there
UNIT_ALLOW="199.241.26.56/32"
says FAIL "opens a network agent-net detect found (199.241.26.56/32)"
UNIT_ALLOW="203.0.113.5"
says WARN "opens one address in a network sb-agent's rules block (203.0.113.5/32): fine for a provider's API"
# More than one address there isn't called fine
UNIT_ALLOW="203.0.113.0/25"
says WARN "opens more than one address in a network sb-agent's rules block (203.0.113.0/25)"
# All of a network you block, or more, fails: that's your block undone, such as the router's address
for UNIT_ALLOW in 203.0.113.0/24 203.0.0.0/16; do
    says FAIL "opens all of 203.0.113.0/24, which sb-agent's rules block"
done
# A block wider than a private range counts too: missing from the proxy's deny list, it fails
cp "$NET_CONF" "$T/net.conf.kept"
echo 'block-network 100.0.0.0/8 wide' >>"$NET_CONF"
UNIT_ALLOW=""
says FAIL "lacks IPAddressDeny=100.0.0.0/8"
mv "$T/net.conf.kept" "$NET_CONF"
# A network detect found inside a block of yours (your own /48, say) is judged as yours: one
# address there, such as your LLM gateway's, warns rather than fails as detected
cp "$NET_DETECTED" "$T/detected.kept"
echo 'block-network 203.0.113.64/26 your network (detected 2026-01-02)' >>"$NET_DETECTED"
UNIT_ALLOW="203.0.113.70"
says WARN "opens one address in a network sb-agent's rules block (203.0.113.70/32)"
# but a single address detect found, this network's public one, stays detected under a block of
# yours, so allowing it fails: it leads back into your router
echo 'block-network 203.0.113.9 public IPv4 of this network (detected 2026-01-02)' >>"$NET_DETECTED"
UNIT_ALLOW="203.0.113.9"
says FAIL "opens a network agent-net detect found (203.0.113.9/32)"
mv "$T/detected.kept" "$NET_DETECTED"
# Two gateway allows of two families: each line names its own gateway
ip() { case "$*" in "-6 "*) echo "default via fe80::1 dev enp1s0 proto ra" ;; *) echo "default via 192.168.1.1 dev enp1s0 proto dhcp" ;; esac; }
UNIT_ALLOW="192.168.1.1/32 fe80::1"
says FAIL "opens this VM's gateway, 192.168.1.1, to it (192.168.1.1/32)"
says FAIL "opens this VM's gateway, fe80::1, to it (fe80::1/128)"
# So does your block of one address inside a private range, such as the router's LAN address
cp "$NET_CONF" "$T/net.conf.kept"
echo 'block-network 10.9.9.9 my router' >>"$NET_CONF"
UNIT_ALLOW="10.9.9.9"
says FAIL "opens all of 10.9.9.9/32, which sb-agent's rules block"
mv "$T/net.conf.kept" "$NET_CONF"
UNIT_ALLOW=""
# With no detected.conf, your own blocks still count
mv "$NET_DETECTED" "$T/detected.off"
UNIT_DROP="203.0.113.0/24"
says FAIL "IPAddressDeny=203.0.113.0/24"
UNIT_DROP=""
mv "$T/detected.off" "$NET_DETECTED"
# A python3 that fails is a failure, and the private networks are still checked without it
python3() { return 1; }
says FAIL "couldn't check the proxy's IPAddressAllow"
UNIT_DROP="192.168.0.0/16"
says FAIL "IPAddressDeny=192.168.0.0/16"
UNIT_DROP=""
unset -f python3
# An allow on the slice counts as the unit's
UNIT_ALLOW="" SLICE_ALLOW="192.168.0.0/16"
says FAIL "opens whole private networks to it (192.168.0.0/16)"
SLICE_ALLOW=""
# A gateway through a device, with no address, isn't a crash that passes
ip() { echo "default dev wg0 scope link"; }
UNIT_ALLOW="10.20.0.0/16"
says WARN "wider than one address"
UNIT_ALLOW=""
AGENT_GROUPS="sb-agent kvm sb-llm-proxy"
says FAIL "sb-agent is in the sb-llm-proxy group, so it can read the keys"
AGENT_GROUPS="sb-agent kvm"
# Opening a key by name needs only x on the folder; listing it needs only r
for mode in 700 311 100 400; do
    chmod "$mode" "$KEYS"
    says FAIL "sb-agent can open $KEYS"
done
chmod 000 "$KEYS"
ME=sb-admin
says PASS "only root and the proxy can read the keys"
LOOSE="$KEYS/anthropic"
says FAIL "not private enough: $KEYS/anthropic"
LOOSE="find: '$KEYS': No such file or directory" FIND_RC=1
says FAIL "not private enough: $KEYS can't be read"
LOOSE="" FIND_RC=0 SUDO_OK=false
says SKIP "the keys' permissions (needs root: run sudo -v, then this again)"
no_unexpected

# --- Where core dumps go ---
# core PATTERN WANT: with core_pattern set to PATTERN, check_core_dumps prints one line, WANT
core() {
    local out
    printf '%s\n' "$1" >"$CORE_PATTERN"
    out="$(check_core_dumps)"
    if [ "$(wc -l <<<"$out")" -ne 1 ] || ! grep -qF -- "$2" <<<"$out"; then
        bad "core_pattern '$1': expected one line with '$2', got: $out"
    fi
}
core "core" "PASS: the kernel writes core dumps itself"
core "/var/crash/core.%e.%p" "PASS: the kernel writes core dumps itself"
core "|/usr/lib/systemd/systemd-coredump %P %u %g %s %t %c %h %d %F" "PASS: core dumps go to systemd-coredump"
core "|/lib/systemd/systemd-coredump %P" "PASS: core dumps go to systemd-coredump"
# Ubuntu's apport sets this
core "|/usr/share/apport/apport -p%p -s%s -c%c -d%d -P%P -u%u -g%g -F%F -- %E" \
    "FAIL: core dumps go to apport"
core "| /usr/share/apport/apport %p" "FAIL: core dumps go to apport"
core "|/usr/bin/other-handler %p" "WARN: core dumps go to /usr/bin/other-handler"
# Linux 6.16 and later can send the dump to a socket: @PATH, or @@PATH. It isn't a file.
core "@/run/systemd/coredump" "PASS: core dumps go to systemd-coredump"
core "@@/run/systemd/coredump" "PASS: core dumps go to systemd-coredump"
core "@/run/other/core.sock" "WARN: core dumps go to /run/other/core.sock"
core "@@/run/other/core.sock" "WARN: core dumps go to /run/other/core.sock"
rm -f "$CORE_PATTERN"
out="$(check_core_dumps)"
grep -qF "WARN: can't read $CORE_PATTERN" <<<"$out" || bad "an unreadable core_pattern: got $out"

exit "$FAILED"
