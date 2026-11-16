#!/bin/bash
# The first-run setup must keep reporting during long quiet steps, so nobody takes it for hung.
#
# sb-firstrun belongs in the VM, so this never runs it. It copies out only its heartbeat function and
# defines it here, with sleep and kill replaced by shell functions. Nothing is installed, and nothing
# outside a temp folder is touched.

# The function comes from an eval, which ShellCheck doesn't follow
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

BODY="$(sed -n '/^heartbeat() {$/,/^}$/p' "$REPO_DIR/vm/firstrun/sb-firstrun")"
if [ -z "$BODY" ]; then
    echo "FAILED: heartbeat isn't in vm/firstrun/sb-firstrun"
    exit 1
fi
eval "$BODY"

LOG="$T/log"
HEARTBEAT_SECONDS=0

# heartbeat_lines TICK...: runs it for those minutes, where grow means the setup printed something
# and quiet means it didn't. Prints how many lines it wrote. They go into the log, as in the VM, so
# it must not take its own line for output from the setup.
heartbeat_lines() {
    TICKS=("$@")
    TICK=0
    : >"$LOG"
    kill() { [ "$TICK" -lt "${#TICKS[@]}" ]; }
    sleep() {
        [ "${TICKS[$TICK]}" != grow ] || echo x >>"$LOG"
        TICK=$((TICK + 1))
    }
    heartbeat >>"$LOG"
    grep -c 'Still running' "$LOG"
}

[ "$(heartbeat_lines grow grow grow)" -eq 0 ] || bad "a setup that's printing needs no heartbeat"
[ "$(heartbeat_lines grow quiet quiet grow)" -eq 2 ] || bad "each quiet minute needs a heartbeat"

[ "$FAILED" -eq 0 ] && echo "first-run heartbeat: ok"
exit "$FAILED"
