#!/bin/bash
# Tests that agent-net keeps the LLM proxy off the networks sb-agent's firewall blocks
# (proxy_dropin and update_proxy_filter in vm/agent-net). It checks what the proxy's drop-in holds,
# that every way the rules load writes it (apply at boot and its fallback, a change, detect through
# the boot service, apply without that service, install), and that systemd reloads only when the
# drop-in changed. detect also blocks the network of its public IPv6 address.
#
# Sources the real agent-net, with SB_AGENT_NET_TEST_ROOT pointing at a temp folder, so every file
# it writes is there. systemctl, ensure_installed, start_service_if_inactive, the lock, iptables,
# curl and ip are stubbed before any of its functions runs. A folder of stand-ins that log and
# refuse comes first on PATH, in case anything reaches past the stubs. It refuses to run as root, so
# even a stub that went missing couldn't change this machine.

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
mkdir -p "$T/root" "$T/bin"
for tool in systemctl pkexec sudo nmcli iptables ip6tables iptables-restore ip6tables-restore curl ip \
        dpkg-divert flock; do
    printf '#!/bin/sh\necho "%s $*" >>"%s/reached"\nexit 1\n' "$tool" "$T" >"$T/bin/$tool"
    chmod +x "$T/bin/$tool"
done
export PATH="$T/bin:$PATH"
SB_AGENT_NET_TEST_ROOT="$T/root"
SB_AGENT_NET_TEST_AGENT="$(id -un)"
# shellcheck source=/dev/null
. "$REPO_DIR/vm/agent-net"
# agent-net sets these, and this test checks failures itself
set +e +o pipefail

# The stubs. systemctl logs each call, and restarting sb-agent-net.service runs its ExecStart,
# apply --boot, as systemd would. RELOAD_RC is how daemon-reload ends, and REFUSE makes iptables
# refuse every load.
RELOAD_RC=0
REFUSE=false
systemctl() {
    echo "systemctl $*" >>"$T/calls"
    case "$*" in
        "restart $SERVICE") (apply_main --boot) >>"$T/boot-out" 2>&1 ;;
        daemon-reload) return "$RELOAD_RC" ;;
        *) true ;;
    esac
}
ensure_installed() { :; }
start_service_if_inactive() { :; }
take_lock() { :; }
iptables() { :; }
ip6tables() { :; }
iptables-restore() { cat >/dev/null; [ "$REFUSE" = false ]; }
ip6tables-restore() { cat >/dev/null; [ "$REFUSE" = false ]; }
# The lookups: a public IPv4 address, and over IPv6 the host's address behind a Mac's NAT66
curl() { case " $* " in *" -6 "*) echo 2a02:8109:1234:5600::1 ;; *) echo 1.2.3.4 ;; esac; }
ip() {
    case "$*" in
        *"route show default"*) echo "default via 192.168.122.1 dev enp1s0 proto dhcp" ;;
        *"addr show"*) printf '%s\n' "2: enp1s0    inet 192.168.122.50/24 brd 192.168.122.255 scope global enp1s0" \
                           "2: enp1s0    inet6 2a01:4f8:1:2::5/64 scope global dynamic" ;;
    esac
}

DROPIN="$T/root/etc/systemd/system/sb-llm-proxy.service.d/sb-agent-net.conf"
mkdir -p "$(dirname "$CONF")" "$(dirname "$DETECTED")" "$T/root/proc/net"
: >"$T/root/proc/net/if_inet6"

# denies: the IPAddressDeny= values in FILE (the drop-in), one a line
FILE="$DROPIN"
denies() { sed -n 's/^IPAddressDeny=//p' "$FILE" 2>/dev/null; }
# denied NAME ADDRESS...: FILE holds each ADDRESS
denied() {
    local name="$1" addr
    shift
    for addr in "$@"; do
        denies | grep -qxF -- "$addr" || bad "$name: the drop-in doesn't block $addr: $(denies | tr '\n' ' ')"
    done
}
# not_denied NAME ADDRESS...: FILE holds none of them
not_denied() {
    local name="$1" addr
    shift
    for addr in "$@"; do
        if denies | grep -qxF -- "$addr"; then bad "$name: the drop-in shouldn't block $addr"; fi
    done
}
# reloads: how many times systemd was reloaded since $T/calls was last removed
reloads() { if [ -f "$T/calls" ]; then grep -c '^systemctl daemon-reload$' "$T/calls"; else echo 0; fi; }

# --- What the drop-in holds ---
NETWORKS=(10.0.0.0/8 fc00::/7 64:ff9b::a00:0/104 1.2.3.4 198.51.100.0/24 2a01:4f8:1::/48 0.0.0.0/0 ::/0
    1.2.3.4)
BLOCKS=("127.0.0.0/8 5432 tcp" "1.2.3.5 443 tcp")
FILE="$T/content"
proxy_dropin >"$FILE"
want='1.2.3.4
64:ff9b::102:304/128
198.51.100.0/24
64:ff9b::c633:6400/120
2a01:4f8:1::/48'
[ "$(denies)" = "$want" ] || bad "the drop-in blocks: $(denies | tr '\n' ' '); wanted: $(tr '\n' ' ' <<<"$want")"
# The unit blocks the private networks itself; a block of every address would cut the proxy off
# from the providers, and so would its NAT64 form on an IPv6-only network
not_denied "content" 10.0.0.0/8 fc00::/7 64:ff9b::a00:0/104 0.0.0.0/0 ::/0 64:ff9b::/96 64:ff9b::0:0/96
# Ports can't be in it: IPAddressDeny= takes none
grep -qE '5432|1\.2\.3\.5' "$T/content" && bad "the drop-in has a blocked port's address"
# Nothing that would undo the unit's list or the user's allow
grep -qx 'IPAddressDeny=' "$T/content" && bad "the drop-in has an empty IPAddressDeny=, which clears the unit's list"
grep -q '^IPAddressAllow' "$T/content" && bad "the drop-in sets IPAddressAllow"
bad_lines="$(grep -vE '^(#.*|\[Service\]|IPAddressDeny=[0-9a-f.:/]+)$' "$T/content")"
[ -z "$bad_lines" ] || bad "the drop-in has lines systemd may not read: $bad_lines"
[ "$(grep -c '^\[Service\]$' "$T/content")" -eq 1 ] || bad "the drop-in has no [Service] section"
# Every value is an address or network netrule.py reads
while IFS= read -r addr; do
    netrule canonical "$addr" >/dev/null 2>&1 || bad "the drop-in has a value that isn't a network: $addr"
done < <(denies)
# With no networks blocked, it blocks nothing more
NETWORKS=()
proxy_dropin >"$T/content"
grep -q '^IPAddressDeny' "$T/content" && bad "with nothing blocked, the drop-in still blocks: $(cat "$T/content")"
FILE="$DROPIN"

# --- When it's written, and when systemd reloads ---
rm -f "$DROPIN" "$T/calls"
NETWORKS=(1.2.3.4)
update_proxy_filter
[ -f "$DROPIN" ] || bad "update_proxy_filter didn't write the drop-in"
[ -n "$(find "$DROPIN" -perm 644)" ] || bad "the drop-in isn't mode 644"
[ ! -s "$T/calls" ] || bad "systemctl ran with systemd not running (a chroot): $(cat "$T/calls")"
mkdir -p "$T/root/run/systemd/system"
update_proxy_filter
[ "$(reloads)" -eq 0 ] || bad "systemd reloaded for a drop-in that didn't change"
NETWORKS=(1.2.3.4 198.51.100.0/24)
update_proxy_filter
[ "$(reloads)" -eq 1 ] || bad "systemd didn't reload once for a changed drop-in: $(cat "$T/calls" 2>/dev/null)"
NETWORKS=(1.2.3.4)
RELOAD_RC=1
out="$(update_proxy_filter 2>&1)" || bad "update_proxy_filter failed when daemon-reload did"
grep -qF "sudo systemctl daemon-reload" <<<"$out" || bad "no warning when daemon-reload failed: $out"
RELOAD_RC=0

# --- apply at boot writes it: the rules, the fallback, and when iptables refuses them all ---
# What the boot service would do. The proxy's drop-in must follow the rules files.
CONF_TEXT='block-network 10.0.0.0/8 private network
block-network fc00::/7 private IPv6 networks
block-network 198.51.100.0/24 office
block 127.0.0.0/8 5432 tcp database
allow 10.20.1.5 8443 tcp'
boot() { rm -f "$DROPIN"; (apply_main --boot) >"$T/out" 2>&1; RC=$?; }
echo "$CONF_TEXT" >"$CONF"
echo 'block-network 1.2.3.4 public IPv4 of this network (detected at setup)' >"$DETECTED"
boot
[ "$RC" -eq 0 ] || bad "apply --boot failed: $(head -n 3 "$T/out")"
denied "boot" 198.51.100.0/24 1.2.3.4 64:ff9b::102:304/128
echo 'not a rule at all' >>"$CONF"
boot
[ "$RC" -eq 1 ] || bad "apply --boot with a line it can't read didn't fall back (exit $RC)"
denied "the boot fallback" 198.51.100.0/24 1.2.3.4
not_denied "the boot fallback" 10.0.0.0/8
echo "$CONF_TEXT" >"$CONF"
REFUSE=true
boot
denied "a boot iptables refuses" 198.51.100.0/24 1.2.3.4
REFUSE=false

# --- A change writes it, and so does its undo ---
rm -f "$T/calls"
strict "$T/out" change_main block 192.0.2.0/24 1.2.3.5:443; RC=$?; [ "$RC" -eq 0 ] || bad "block failed: $(head -n 3 "$T/out")"
denied "a block" 192.0.2.0/24 64:ff9b::c000:200/120 198.51.100.0/24 1.2.3.4
not_denied "a block" 1.2.3.5
[ "$(reloads)" -eq 1 ] || bad "a block didn't reload systemd once: $(cat "$T/calls" 2>/dev/null)"
strict "$T/out" change_main remove 192.0.2.0/24; RC=$?; [ "$RC" -eq 0 ] || bad "remove failed: $(head -n 3 "$T/out")"
not_denied "a remove" 192.0.2.0/24 64:ff9b::c000:200/120
# An allow is for sb-agent only: the proxy keeps the block
strict "$T/out" change_main allow 1.2.3.4; RC=$?; [ "$RC" -eq 0 ] || bad "allow failed: $(head -n 3 "$T/out")"
denied "an allow of a detected address" 1.2.3.4
(change_main remove 1.2.3.4) >"$T/out" 2>&1

# --- detect, through the boot service, as it runs in the VM ---
mkdir -p "$T/root/usr/local/bin"
printf '[Unit]\n' >"$T/root/etc/systemd/system/$SERVICE"
printf '#!/bin/sh\nexit 1\n' >"$T/root$AGENT_NET"
chmod +x "$T/root$AGENT_NET"
rm -f "$DETECTED" "$DROPIN" "$T/calls" "$T/boot-out"
strict "$T/out" detect_main; RC=$?; [ "$RC" -eq 0 ] || bad "detect failed: $(head -n 3 "$T/out") $(head -n 3 "$T/boot-out" 2>/dev/null)"
grep -qx "systemctl restart $SERVICE" "$T/calls" || bad "detect didn't load the rules through $SERVICE"
denied "detect" 1.2.3.4 64:ff9b::102:304/128 2a01:4f8:1::/48 198.51.100.0/24 2a02:8109:1234::/48
grep -q '^block-network 2a02:8109:1234::/48 public IPv6 network of this network (detected ' "$DETECTED" ||
    bad "detect didn't keep this network's public IPv6 network: $(cat "$DETECTED")"
grep -q '^found ' "$LAST_LOOKUP6" 2>/dev/null || bad "detect didn't record its IPv6 lookup: $(cat "$LAST_LOOKUP6" 2>&1)"
[ -z "$(public_ipv6_note)" ] || bad "status notes a good IPv6 lookup"
# With an IPv6 route and no answer over IPv6, detect says so, records it, and status notes it
no_ipv6_answer() { curl() { case " $* " in *" -6 "*) return 7 ;; *) echo 1.2.3.4 ;; esac; }; detect_main; }
strict "$T/out" no_ipv6_answer; RC=$?; [ "$RC" -eq 0 ] || bad "detect with no IPv6 answer failed: $(head -n 3 "$T/out")"
grep -q "Couldn't detect this network's public IPv6 address" "$T/out" || bad "detect kept quiet about a failed IPv6 lookup: $(cat "$T/out")"
grep -q '^failed ' "$LAST_LOOKUP6" 2>/dev/null || bad "detect didn't record a failed IPv6 lookup: $(cat "$LAST_LOOKUP6" 2>&1)"
case "$(public_ipv6_note)" in *"IPv6 network may NOT be blocked"*) ;; *) bad "status doesn't note a failed IPv6 lookup" ;; esac
# Each family keeps its own newest MAX_DETECTED, so IPv6 entries never push out an IPv4 one
NEW_ADDR=(); NEW_LABEL=()
for i in 1 2 3 4; do NEW_ADDR+=("2001:db8:$i::/48" "198.51.100.$i"); NEW_LABEL+=(v6 v4); done
(MAX_DETECTED=3; keep_newest_detected; echo "${NEW_ADDR[*]}") >"$T/out"
[ "$(cat "$T/out")" = "2001:db8:1::/48 198.51.100.1 2001:db8:2::/48 198.51.100.2 2001:db8:3::/48 198.51.100.3" ] ||
    bad "detect didn't keep the newest of each family: $(cat "$T/out")"
# Without netrule.py, detect changes nothing, so what it found before stays
cp "$DETECTED" "$T/detected.before"
netrule_broken() { netrule() { return 1; }; detect_main; }
strict "$T/out" netrule_broken; RC=$?; [ "$RC" -ne 0 ] || bad "detect without netrule.py didn't fail"
cmp -s "$DETECTED" "$T/detected.before" || bad "detect without netrule.py changed detected.conf: $(cat "$DETECTED")"
grep -q "netrule.py doesn't run" "$T/out" || bad "detect without netrule.py didn't say why: $(cat "$T/out")"
# A damaged line in detected.conf costs only that line: the networks found before stay
printf '%s\n' 'block-network 203.0.113.7 your router (detected 2026-01-02)' 'not a rule at all' \
    'block-network 203.0.113.700 a typo' >"$DETECTED"
strict "$T/out" detect_main; RC=$?; [ "$RC" -eq 0 ] || bad "detect with a damaged detected.conf failed: $(head -n 3 "$T/out")"
grep -q "lines it can't read" "$T/out" || bad "detect didn't say detected.conf had a line it can't read: $(cat "$T/out")"
grep -qx 'block-network 203.0.113.7 your router (detected 2026-01-02)' "$DETECTED" ||
    bad "detect dropped a network found before, for another line it can't read: $(cat "$DETECTED")"
# A bad address goes too: kept, it would stop the rules loading at every boot
grep -qF '203.0.113.700' "$DETECTED" && bad "detect kept an address netrule.py refuses: $(cat "$DETECTED")"
# The usual case: the bad line is next to the networks the lookups find again. It still goes.
echo 'not a rule at all' >>"$DETECTED"
strict "$T/out" detect_main; RC=$?; [ "$RC" -eq 0 ] || bad "detect with a damaged detected.conf of found networks failed: $(head -n 3 "$T/out")"
if grep -q 'not a rule at all' "$DETECTED"; then bad "detect kept the line it can't read: $(cat "$T/out")"; fi
# A network found before stays when a rule of yours covers it now, so it's still blocked if you remove
# that rule
echo 'block-network 198.51.100.7 your router (detected 2026-01-02)' >"$DETECTED"
strict "$T/out" detect_main; RC=$?; [ "$RC" -eq 0 ] || bad "detect with a covered network failed: $(head -n 3 "$T/out")"
grep -qx 'block-network 198.51.100.7 your router (detected 2026-01-02)' "$DETECTED" ||
    bad "detect dropped a network found before that a rule of yours covers: $(cat "$DETECTED")"
# One found for the first time while a rule of yours covers it goes in too
cp "$CONF" "$T/conf.kept"
echo 'block-network 1.2.3.0/24 mine' >>"$CONF"
rm -f "$DETECTED"
strict "$T/out" detect_main; RC=$?; [ "$RC" -eq 0 ] || bad "detect with a rule over the found address failed: $(head -n 3 "$T/out")"
grep -q '^block-network 1\.2\.3\.4 public IPv4 of this network' "$DETECTED" ||
    bad "detect left out an address a rule of yours covers, which removing that rule would open: $(cat "$DETECTED")"
grep -q '1.2.3.4 (blocked in .* too)' "$T/out" || bad "detect didn't say a rule of yours covers it too: $(cat "$T/out")"
mv "$T/conf.kept" "$CONF"

# --- apply by hand without the boot service loads them itself ---
rm -f "$T/root/etc/systemd/system/$SERVICE" "$DROPIN"
strict "$T/out" apply_main; RC=$?; [ "$RC" -eq 0 ] || bad "apply without $SERVICE failed: $(head -n 3 "$T/out")"
denied "apply without $SERVICE" 1.2.3.4 198.51.100.0/24

# --- install writes it in the installer's chroot, where nothing reloads ---
rm -rf "$T/root/run/systemd/system" "$DROPIN" "$T/calls"
strict "$T/out" install_main; RC=$?; [ "$RC" -eq 0 ] || bad "install failed: $(head -n 3 "$T/out")"
denied "install" 1.2.3.4 198.51.100.0/24
[ "$(reloads)" -eq 0 ] || bad "install reloaded systemd in a chroot"

# --- The docs name the drop-in ---
name="${DROPIN#"$T/root"}"
[ "$name" = "${PROXY_DROPIN#"$ROOT"}" ] || bad "the drop-in is at ${PROXY_DROPIN#"$ROOT"}, not $name"
grep -qF "| \`$name\` |" "$REPO_DIR/docs/firewall.md" || bad "docs/firewall.md's Files and logs table doesn't list $name"
grep -qF "\`$name\`" "$REPO_DIR/docs/llm-proxy.md" || bad "docs/llm-proxy.md doesn't name $name"
grep -qF "${name##*/system/}" "$REPO_DIR/vm/sb-llm-proxy.service" || bad "sb-llm-proxy.service's comment doesn't name its drop-in"

[ ! -e "$T/reached" ] || bad "a real command was reached: $(cat "$T/reached")"
[ "$FAILED" -eq 0 ] && echo "the LLM proxy's filter: ok"
exit "$FAILED"
