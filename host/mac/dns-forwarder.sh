#!/bin/bash
# Mac only: a DNS server for VMs on UTM's Shared Network (NAT) that looks names up the way the Mac
# does. It copies every resolver `scutil --dns` lists into dnsmasq, so a VPN's company domains go to
# the VPN's DNS servers and every other name to the Mac's default ones (your router's, say). For when
# the Mac's own DNS for its VMs (192.168.64.1, port 53) stops answering while a VPN is up. Point the
# VM at it with setup.sh --dns 192.168.64.1:5300; docs/dns.md has the steps.
#
# Usage: host/mac/dns-forwarder.sh [--address IP] [--port N] [--log] [--print]
#   --address IP  the Mac's address on the VMs' network (default 192.168.64.1; in the VM, the
#                 default gateway that `ip route` shows)
#   --port N      default 5300, so it doesn't clash with the Mac's own DNS on port 53
#   --log         show every query in this terminal
#   --print       print the dnsmasq configuration and stop
#
# It runs dnsmasq (brew install dnsmasq) in the foreground as you, until Ctrl+C: only a --port below
# 1024 needs sudo. Start it once a VM is running (UTM adds the address then), and again whenever the
# VPN connects or disconnects, which changes the Mac's resolvers. It listens only on --address, so
# it isn't offered on your LAN; docs/dns.md says who can still reach it. Works with macOS's
# /bin/bash 3.2 and BSD tools.

set -euo pipefail

# Ranges such as [0-9] must mean ASCII: in a UTF-8 locale they also match ², ٣ and é. Only this shell
# changes, as LC_COLLATE isn't exported; LC_ALL would override it, so its value moves to LANG.
if [ -n "${LC_ALL:-}" ]; then export LANG="$LC_ALL"; unset LC_ALL; fi
LC_COLLATE=C

ADDRESS=192.168.64.1
PORT=5300
LOG=false
PRINT=false
# The repo, following a symlink to this script (one in ~/bin, say), as setup.sh does
SELF="$0"
while [ -L "$SELF" ]; do
    LINK="$(readlink "$SELF")"
    case "$LINK" in /*) SELF="$LINK" ;; *) SELF="$(dirname -- "$SELF")/$LINK" ;; esac
done
REPO="$(CDPATH='' cd -P -- "$(dirname -- "$SELF")/../.." && pwd -P)"
CONF="$REPO/.build/dns-forwarder.conf"

die() {
    echo "Error: $*" >&2
    exit 1
}

usage() {
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --address) [ $# -ge 2 ] || die "--address needs an IP address"; ADDRESS="$2"; shift 2 ;;
        --port)    [ $# -ge 2 ] || die "--port needs a number"; PORT="$2"; shift 2 ;;
        --log)     LOG=true; shift ;;
        --print)   PRINT=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         die "unknown option '$1' (see --help)" ;;
    esac
done
[[ "$ADDRESS" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--address: '$ADDRESS' isn't an IPv4 address"
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "--port: '$PORT' isn't a port number"

# servers: dnsmasq server= lines for the resolvers in `scutil --dns`. Only its first part: the second
# ("for scoped queries") repeats them for each interface. A resolver with a domain (a VPN's company
# domain, a reverse zone like 10.in-addr.arpa) becomes server=/DOMAIN/IP, one without (the Mac's
# default) server=IP. A resolver on a port other than 53 adds #PORT to each IP. Resolvers with no
# nameserver (mDNS ones, e.g. local) give nothing, and link-local IPv6 servers (fe80::1%15) are left
# out. scutil lists a resolver's port after its nameservers, so a resolver's lines are printed once
# all of it is read.
servers() {
    local out
    # Output first, then awk: its exit stopping early could fail the pipe (pipefail)
    out="$(scutil --dns)" || return 1
    awk '
        function flush(   i, ip, line) {
            for (i = 1; i <= n; i++) {
                ip = ns[i] (port == "" || port == 53 ? "" : "#" port)
                line = (domain == "" ? "server=" ip : "server=/" domain "/" ip)
                if (!seen[line]++) print line
            }
            n = 0; domain = ""; port = ""
        }
        /^DNS configuration \(for scoped queries\)/ { exit }
        /^resolver #/ { flush() }
        $1 == "domain" && $2 == ":" { domain = $3 }
        # configd prints the port with %hd, so one above 32767 would show as negative
        $1 == "port" && $2 == ":" && $3 ~ /^-?[0-9]+$/ { port = ($3 < 0 ? $3 + 65536 : $3 + 0) }
        $1 ~ /^nameserver\[[0-9]+\]$/ && $2 == ":" && $3 !~ /%/ { ns[++n] = $3 }
        END { flush() }' <<< "$out"
}

SERVERS="$(servers)" || die "scutil --dns failed"
[ -n "$SERVERS" ] || die "scutil --dns lists no DNS servers. Is this Mac online?"
DEFAULTS="$(awk '/^server=[^\/]/ { n++ } END { print n + 0 }' <<< "$SERVERS")"
DOMAINS="$(awk -F/ '/^server=\// && !seen[$2]++ { n++ } END { print n + 0 }' <<< "$SERVERS")"

mkdir -p "$(dirname "$CONF")"
{
    echo "# Made by host/mac/dns-forwarder.sh from scutil --dns, $(date '+%Y-%m-%d %H:%M')"
    echo "port=$PORT"
    echo "listen-address=$ADDRESS"
    echo "bind-interfaces"
    # No pid file: its default place is a system folder, which only root can write to
    echo "pid-file="
    echo "no-resolv"
    echo "no-hosts"
    if $LOG; then
        echo "log-queries"
        echo "log-facility=-"
    fi
    echo "$SERVERS"
} > "$CONF"

if $PRINT; then
    cat "$CONF"
    exit 0
fi

DNSMASQ="$(command -v dnsmasq || true)"
for candidate in /opt/homebrew/sbin/dnsmasq /usr/local/sbin/dnsmasq; do
    if [ -z "$DNSMASQ" ] && [ -x "$candidate" ]; then
        DNSMASQ="$candidate"
    fi
done
[ -n "$DNSMASQ" ] || die "dnsmasq isn't installed. Install it with: brew install dnsmasq"
# Output first, then awk: a reader stopping early could fail the pipe (pipefail). The interface
# that has the address, and whether it's vmnet's: a bridge whose members are all VMs (vmenet), as
# UTM's Shared Network is (bridge100, say). Only that may get answers. On the LAN's or a VPN's
# address, or on another bridge (Thunderbolt Bridge, or Internet Sharing's), every machine there
# could look up your company's names.
interfaces="$(ifconfig)" || true
found="$(A="$ADDRESS" awk '
    function report() { if (has && !done) { print name "\t" (vms > 0 && others == 0 ? "vmnet" : "other"); done = 1 } }
    /^[^ \t]/ { report(); sub(/:.*/, ""); name = $0; has = 0; vms = 0; others = 0; next }
    $1 == "inet" && $2 == ENVIRON["A"] { has = 1 }
    $1 == "member:" { if ($2 ~ /^vmenet[0-9]+$/) vms++; else others++ }
    END { report() }' <<< "$interfaces")"
IFS=$'\t' read -r interface kind <<< "$found" || true
[ -n "$interface" ] ||
    die "no interface on this Mac has $ADDRESS. Start the VM first (UTM adds the address while a VM on its Shared Network runs), or give the VM's default gateway (ip route, in the VM) with --address."
case "$interface/$kind" in
  bridge[0-9]*/vmnet) ;;
  *) die "$ADDRESS is on $interface, not on UTM's Shared Network (a bridge of VMs only, such as bridge100): answering there would let every machine on that network look up your company's names. Give the VM's default gateway (ip route, in the VM) with --address. For bridged networking, see docs/dns.md." ;;
esac

echo "Answering DNS on $ADDRESS port $PORT, like this Mac: $DOMAINS domain(s) to their own servers, other names to $DEFAULTS default server(s)."
[ "$DEFAULTS" -gt 0 ] || echo "Warning: scutil --dns has no default DNS server, so only the listed domains will resolve." >&2
echo "Configuration: $CONF (--print shows it). Ctrl+C stops; run this again when the VPN connects or disconnects."
echo "Test it in the VM: dig @$ADDRESS -p $PORT ubuntu.com"
echo "Use it: $(printf '%q' "$REPO/setup.sh") --dns $ADDRESS:$PORT, or in a VM you have, docs/dns.md#change-dns-in-a-vm"
# A daemon that faces the network shouldn't have root it doesn't need: only ports below 1024 do
if [ "$PORT" -lt 1024 ]; then
    exec sudo "$DNSMASQ" --keep-in-foreground --conf-file="$CONF"
fi
exec "$DNSMASQ" --keep-in-foreground --conf-file="$CONF"
