# shellcheck shell=bash
# Sourced first by every tests/test-*.sh. Sets set -u, REPO_DIR (the repo's top folder), T (a temp
# folder, removed on exit: a test that sets its own EXIT trap removes it there) and FAILED, which
# bad sets to 1. Each test ends with: exit "$FAILED"

set -u
# Each test uses some of these
# shellcheck disable=SC2034
REPO_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
FAILED=0

# bad MESSAGE: reports a failed check; the test then exits 1
bad() { echo "FAILED: $1"; FAILED=1; }

# strict OUT COMMAND...: runs COMMAND (a function the test loaded) in a subshell under set -euo
# pipefail, as the scripts run, with its output in OUT, and returns its status. Call it as a plain
# statement, then check $?: on the left of || or &&, or in an if, bash ignores set -e inside it too,
# so a command that fails in real use would carry on here.
strict() {
    local out="$1"
    shift
    ( set -euo pipefail; "$@" ) >"$out" 2>&1
}

# unexpected CALL: for a stand-in asked for something it wasn't written for. A stand-in often runs in
# $(...), where bad's FAILED=1 is lost, so this logs CALL to a file instead. A test that uses it runs
# no_unexpected before it exits, which fails the test if anything was logged.
unexpected() { echo "$*" >>"$T/unexpected"; return 1; }
no_unexpected() {
    [ ! -s "$T/unexpected" ] || bad "a stand-in was asked for something unexpected: $(tr '\n' ';' <"$T/unexpected")"
}

# missing_flags LOG FLAGS: prints each "CALL FLAG" line of FLAGS that a call in LOG left out, or that
# LOG has no CALL for at all. LOG has a line per call: CALL, then its arguments.
missing_flags() {
    local call flag
    while read -r call flag; do
        if ! grep -q "^$call " "$1" || grep "^$call " "$1" | grep -qv " $flag\( \|\$\)"; then
            echo "$call $flag"
        fi
    done <<<"$2"
}
