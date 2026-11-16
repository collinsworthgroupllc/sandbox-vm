#!/bin/bash
# setup.sh's Mac backend (backend_vm_address in host/mac/vm-state.sh) takes the VM's IPv4 address
# from utmctl ip-address's answer, with mac_first_ipv4 (host/mac/vm-ipv4.sh). Under pipefail, a long
# answer mustn't fail the lookup, and only a strict address that isn't loopback or link-local
# counts.
#
# The two functions are plain bash, so they're copied out and run here, on any host, with a
# stand-in utmctl. Nothing else in the Mac code is copied or run.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
set -o pipefail

for f in "mac_first_ipv4 host/mac/vm-ipv4.sh" "backend_vm_address host/mac/vm-state.sh"; do
    fn="$(sed -n "/^${f% *}() {\$/,/^}\$/p" "$REPO_DIR/${f#* }")"
    if [ -z "$fn" ]; then
        echo "FAILED: ${f#* } has no ${f% *}"
        exit 1
    fi
    eval "$fn"
done

# The stand-in utmctl prints $T/answer and exits with $T/status. With status 0 it is cat, so a
# closed pipe stops it, as it would stop utmctl.
# shellcheck disable=SC2034  # backend_vm_address reads it
UTMCTL="$T/utmctl"
cat >"$UTMCTL" <<EOF
#!/bin/sh
[ "\$(cat "$T/status")" != 0 ] || exec cat "$T/answer"
cat "$T/answer"
exit "\$(cat "$T/status")"
EOF
chmod +x "$UTMCTL"

# answer STATUS LINE...: what utmctl prints and its exit status
answer() {
    echo "$1" >"$T/status"
    shift
    printf '%s\n' "$@" >"$T/answer"
}

# gives WHAT ADDRESS: backend_vm_address succeeds and prints ADDRESS (empty: nothing)
gives() {
    local out rc=0
    out="$(backend_vm_address vm)" || rc=$?
    [ "$rc" -eq 0 ] || bad "$1: exit status $rc"
    [ "$out" = "$2" ] || bad "$1: gave '$out', not '$2'"
}

answer 0 fe80::1 127.0.0.1 169.254.3.4 10.0.0 192.168.64.5 192.168.64.6
gives "the first strict address that isn't loopback or link-local" 192.168.64.5
answer 0 fe80::1
gives "no IPv4 address" ""
answer 1 192.168.64.5
if out="$(backend_vm_address vm)"; then bad "a failed utmctl gave '$out'"; fi
# Far more than a pipe holds after the address: awk stops at the address, and that's not a failure
answer 0 192.168.64.5
awk 'BEGIN { for (i = 0; i < 100000; i++) print "192.168.64.200" }' >>"$T/answer"
gives "a long answer" 192.168.64.5

[ "$FAILED" -eq 0 ] && echo "the Mac's VM address lookup: ok"
exit "$FAILED"
