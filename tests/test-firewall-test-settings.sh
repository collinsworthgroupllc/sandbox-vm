#!/bin/bash
# Tests that agent-net's test settings only work when a test sources it, so that nobody can set them
# on the real command. Runs only the block that reads them, copied out: never agent-net itself.

# The copied lines and the child shell expand these, not this script
# shellcheck disable=SC2016

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
AGENT_NET="$REPO_DIR/vm/agent-net"

# The block runs from ROOT="" to the first fi on a line of its own
sed -n '/^ROOT=""$/,/^fi$/p' "$AGENT_NET" >"$T/lines.sh"
if [ ! -s "$T/lines.sh" ]; then
    echo "FAILED: the block that reads the test settings isn't in vm/agent-net"
    exit 1
fi
# Every read of a setting must be in the block, so none escapes its check
in_block="$(grep -c 'SB_AGENT_NET_TEST_' "$T/lines.sh")"
in_file="$(grep -v '^[[:space:]]*#' "$AGENT_NET" | grep -c 'SB_AGENT_NET_TEST_')"
[ "$in_block" -eq 3 ] || bad "the block reads $in_block test settings, not 3"
[ "$in_file" -eq "$in_block" ] || bad "agent-net reads a test setting outside the block"
echo 'echo "[$ROOT] [$AGENT_USER] [$ADMIN_USER]"' >>"$T/lines.sh"

export SB_AGENT_NET_TEST_ROOT=/a/test/folder
export SB_AGENT_NET_TEST_AGENT=test-agent
export SB_AGENT_NET_TEST_ADMIN=test-admin
got="$("$BASH" "$T/lines.sh")"
[ "$got" = "[] [sb-agent] [sb-admin]" ] || bad "run as a command: $got"
got="$("$BASH" -c '. "$1"' _ "$T/lines.sh")"
[ "$got" = "[/a/test/folder] [test-agent] [test-admin]" ] || bad "sourced: $got"

[ "$FAILED" -eq 0 ] && echo "agent-net's test settings: ok"
exit "$FAILED"
