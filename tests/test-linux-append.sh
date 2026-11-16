#!/bin/bash
# linux_append (host/linux/helpers.sh) adds to a list kept in a variable, by the variable's name. It
# must work under setup.sh's set -euo pipefail, whether the variable is unset, empty or set.

# The variables are read by name, through linux_append
# shellcheck disable=SC2034

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/linux/helpers.sh"

# appends VAR WANT VALUE...: appends each VALUE to VAR, in a shell like setup.sh's; VAR must then be WANT
appends() {
    local var="$1" want="$2" got rc
    shift 2
    # A plain statement: in an if, bash would ignore set -e inside the $(...) too
    got="$(set -euo pipefail; for v in "$@"; do linux_append "$var" "$v"; done; printf '%s' "${!var}")"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$var: linux_append failed"
        return
    fi
    [ "$got" = "$want" ] || bad "$var: got '$got', wanted '$want'"
}

unset held
appends held "vm1 (2 GiB)" "vm1 (2 GiB)"
appends held "vm1, vm2 (3 GiB)" vm1 "vm2 (3 GiB)"

wired=""
appends wired "eth0" eth0
appends wired "eth0, eth1 (DOWN)" eth0 "eth1 (DOWN)"

bridges="br0 (port eth0)"
appends bridges "br0 (port eth0), br1 (port eth1)" "br1 (port eth1)"

# A value with quotes, $ and backslashes is kept as it is
unset growers
appends growers "a \"b\" \$c \\d" "a \"b\" \$c \\d"

[ "$FAILED" -eq 0 ] && echo "linux_append: ok"
exit "$FAILED"
