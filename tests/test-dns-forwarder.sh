#!/bin/bash
# host/mac/dns-forwarder.sh runs dnsmasq without root unless its port needs it: a network-facing daemon
# shouldn't have root it doesn't use.
#
# Runs a copy of the script in a temp folder, with scutil, ifconfig, sudo and dnsmasq replaced by stubs
# first on PATH, so no daemon starts, no password is asked for, and it runs on any host. Where the real
# dnsmasq is installed, it only reads the generated configuration (--test).

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
REAL_DNSMASQ="$(command -v dnsmasq 2>/dev/null || true)"
[ -n "$REAL_DNSMASQ" ] || [ ! -x /usr/sbin/dnsmasq ] || REAL_DNSMASQ=/usr/sbin/dnsmasq

# A copy, so its configuration goes to the temp folder's .build, not this repo's
mkdir -p "$T/repo/host/mac" "$T/bin"
cp "$REPO_DIR/host/mac/dns-forwarder.sh" "$T/repo/host/mac/"
CONF="$T/repo/.build/dns-forwarder.conf"

cat >"$T/bin/scutil" <<'EOF'
#!/bin/sh
cat <<'OUT'
DNS configuration

resolver #1
  nameserver[0] : 192.168.1.1

resolver #2
  domain   : dev.test
  nameserver[0] : 127.0.0.1
  port     : 5353

resolver #3
  domain   : corp.example
  nameserver[0] : 10.1.1.1

resolver #4
  nameserver[0] : fe80::1%15

resolver #5
  domain   : high.example
  nameserver[0] : 10.2.2.2
  nameserver[1] : 10.2.2.3
  port     : -12001

resolver #6
  domain   : port53.example
  nameserver[0] : 10.3.3.3
  port     : 53

DNS configuration (for scoped queries)

resolver #1
  nameserver[0] : 9.9.9.9
OUT
EOF
# en0 is the LAN; bridge100 is UTM's Shared Network, with a VM as its member; bridge0 is Thunderbolt
# Bridge, and bridge101 is Internet Sharing's, which has a VM and a cable
cat >"$T/bin/ifconfig" <<'EOF'
#!/bin/sh
printf 'en0: flags=8863<UP>\n\tinet 10.0.0.5 netmask 0xffffff00\n'
printf 'bridge0: flags=8863<UP>\n\tinet 169.254.7.7 netmask 0xffff0000\n\tmember: en1 flags=3<LEARNING,DISCOVER>\n'
printf 'bridge100: flags=8863<UP>\n\tinet 192.168.64.1 netmask 0xffffff00\n\tmember: vmenet0 flags=3<LEARNING,DISCOVER>\n'
printf 'bridge101: flags=8863<UP>\n\tinet 192.168.2.1 netmask 0xffffff00\n\tmember: vmenet1 flags=3<LEARNING,DISCOVER>\n\tmember: en5 flags=3<LEARNING,DISCOVER>\n'
EOF
printf '#!/bin/sh\necho "RAN sudo $*"\n' >"$T/bin/sudo"
printf '#!/bin/sh\necho "RAN dnsmasq $*"\n' >"$T/bin/dnsmasq"
chmod +x "$T"/bin/*

# forwarder ARGS...: runs the copy; its output is in $T/out, and RC is its exit status
forwarder() {
    PATH="$T/bin:$PATH" "$BASH" "$T/repo/host/mac/dns-forwarder.sh" "$@" >"$T/out" 2>&1 </dev/null
    RC=$?
}
ran_directly() { grep -q '^RAN dnsmasq ' "$T/out" || bad "$1: dnsmasq didn't run by itself: $(tail -n 1 "$T/out" | cut -c1-90)"; }
ran_with_sudo() { grep -q '^RAN sudo .*dnsmasq ' "$T/out" || bad "$1: dnsmasq didn't run with sudo: $(tail -n 1 "$T/out" | cut -c1-90)"; }

# --- ifconfig still writing when grep has found the address isn't a failure ---
mv "$T/bin/ifconfig" "$T/ifconfig.short"
printf '#!/bin/sh\nprintf "bridge100: flags=8863<UP>\\n\\tinet 192.168.64.1 netmask 0xffffff00\\n\\tmember: vmenet0 flags=3\\n"\nseq 1 200000\n' >"$T/bin/ifconfig"
chmod +x "$T/bin/ifconfig"
forwarder
ran_directly "a long ifconfig"
mv "$T/ifconfig.short" "$T/bin/ifconfig"

# --- Root only when the port needs it ---
forwarder
ran_directly "the default port"
if grep -q '^RAN sudo' "$T/out"; then bad "the default port used sudo"; fi
forwarder --port 1024
ran_directly "port 1024"
forwarder --port 1023
ran_with_sudo "port 1023"
forwarder --port 53
ran_with_sudo "port 53"

# --- The configuration ---
forwarder
for line in 'port=5300' 'listen-address=192.168.64.1' 'bind-interfaces' 'no-resolv' 'no-hosts' 'pid-file=' \
    'server=192.168.1.1' 'server=/corp.example/10.1.1.1' 'server=/dev.test/127.0.0.1#5353' \
    'server=/high.example/10.2.2.2#53535' 'server=/high.example/10.2.2.3#53535' \
    'server=/port53.example/10.3.3.3'; do
    grep -qxF "$line" "$CONF" || bad "the configuration has no line: $line"
done
if grep -q '9\.9\.9\.9' "$CONF"; then bad "it took a resolver from the scoped queries"; fi
if grep -q 'fe80' "$CONF"; then bad "it took a link-local server"; fi
if grep -q '^server=/corp\.example/.*#' "$CONF"; then bad "a resolver's port went to the next one"; fi
if [ -n "$REAL_DNSMASQ" ]; then
    "$REAL_DNSMASQ" --test --conf-file="$CONF" >"$T/test" 2>&1 || bad "dnsmasq rejects the configuration: $(tail -n 1 "$T/test")"
fi

# --- What stops it ---
forwarder --print
if grep -q '^RAN ' "$T/out"; then bad "--print ran dnsmasq"; fi
forwarder --port 99999
[ "$RC" -ne 0 ] || bad "a port out of range wasn't refused"
forwarder --address 10.9.9.9
[ "$RC" -ne 0 ] || bad "an address no interface has wasn't refused"
# The LAN's address (en0) would answer every machine on the LAN
forwarder --address 10.0.0.5
if [ "$RC" -eq 0 ] || ! grep -q "is on en0, not on UTM's Shared Network" "$T/out"; then
    bad "the LAN's address wasn't refused: $(tail -n 1 "$T/out")"
fi
# So would another bridge's: Thunderbolt Bridge, or one with a cable as well as a VM
for case in "169.254.7.7 bridge0" "192.168.2.1 bridge101"; do
    forwarder --address "${case% *}"
    if [ "$RC" -eq 0 ] || ! grep -q "is on ${case#* }, not on UTM's Shared Network" "$T/out"; then
        bad "the address on ${case#* } wasn't refused: $(tail -n 1 "$T/out")"
    fi
done
# The hint names setup.sh by its full path, for the other terminal it's run in
forwarder
grep -qF "Use it: $T/repo/setup.sh --dns 192.168.64.1:5300" "$T/out" || bad "the hint doesn't give setup.sh's full path: $(grep 'Use it' "$T/out")"

# --- Run as dns.md says, from the repo, with CDPATH exported: the configuration still goes to .build ---
rm -f "$CONF"
(cd "$T/repo" && CDPATH=. PATH="$T/bin:$PATH" "$BASH" host/mac/dns-forwarder.sh >"$T/out" 2>&1 </dev/null)
[ -f "$CONF" ] || bad "with CDPATH exported, the configuration went elsewhere: $(grep -i configuration "$T/out" | head -n 1)"
# --- Run through a symlink in another folder: the configuration still goes to the repo's .build ---
rm -f "$CONF"
# (Two folders down, so that a copy that doesn't follow the link still writes inside $T)
mkdir -p "$T/links/bin"
ln -s "$T/repo/host/mac/dns-forwarder.sh" "$T/links/bin/dns-forwarder"
(cd "$T" && PATH="$T/bin:$PATH" "$BASH" links/bin/dns-forwarder >"$T/out" 2>&1 </dev/null)
[ -f "$CONF" ] || bad "through a symlink, the configuration went elsewhere: $(grep -i configuration "$T/out" | head -n 1)"

[ "$FAILED" -eq 0 ] && echo "dns forwarder: ok"
exit "$FAILED"
