#!/bin/bash
# verify-vm's HTTPS check: it passes when the first site answers, or when only the second does (one
# site can time out now and then), and fails with curl's errors when none answers.
#
# verify-vm belongs in the VM, so this copies out only check_https and HTTPS_SITES and runs them
# with curl as a shell function. Nothing goes on the network.

# The copied-out function, which ShellCheck doesn't follow, calls these and reads these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"

fn="$(sed -n '/^check_https() {$/,/^}$/p' "$VERIFY")"
line="$(grep '^HTTPS_SITES=(.*)$' "$VERIFY")"
if [ -z "$fn" ] || [ -z "$line" ]; then
    bad "verify-vm has no check_https or HTTPS_SITES"
    exit 1
fi
eval "$fn"
eval "$line"
grep -qx '    check_https' "$VERIFY" || bad "check_network doesn't run check_https"
[ "${#HTTPS_SITES[@]}" -ge 2 ] || bad "check_https has only one site to try: ${HTTPS_SITES[*]}"

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; }

# curl answers for the sites listed in UP, and times out for the others, as curl prints it
UP=""
curl() {
    local url="${*: -1}"
    case " $UP " in *" $url "*) return 0 ;; esac
    echo "curl: (28) Operation timed out after 15002 milliseconds with 0 bytes received" >&2
    return 28
}

UP="${HTTPS_SITES[0]}"
out="$(check_https)"
[ "$out" = "PASS: HTTPS to the internet works (${HTTPS_SITES[0]} answered)" ] || bad "the first site answered, but: $out"
UP="${HTTPS_SITES[1]}"
out="$(check_https)"
[ "$out" = "PASS: HTTPS to the internet works (${HTTPS_SITES[1]} answered)" ] || bad "the second site answered, but: $out"
UP=""
out="$(check_https)"
case "$out" in
    "FAIL: HTTPS to the internet works: no site answered; ${HTTPS_SITES[0]}: curl: (28) Operation timed out"*"; ${HTTPS_SITES[1]}: curl: (28)"*) ;;
    *) bad "no site answered, but: $out" ;;
esac

[ "$FAILED" -eq 0 ] && echo "verify-vm HTTPS check: ok"
exit "$FAILED"
