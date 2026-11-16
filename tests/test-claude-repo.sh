#!/bin/bash
# The Claude desktop app comes from Anthropic's apt repository, which must be trusted only with the
# signing key whose fingerprint Anthropic publishes, in vm/dev-tools-system.sh.
#
# That script belongs in the VM, so this never runs it, and neither should any test on a host. It
# copies out only add_claude_repo, and runs it with curl, gpg, install and apt-get replaced by shell
# functions and its two file paths in a temp folder. Nothing is downloaded or installed.

# The eval, which ShellCheck doesn't follow, calls the stubs and reads the CLAUDE_ settings
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/vm/dev-tools-system.sh"
CODE="$(sed -n '/^add_claude_repo() {$/,/^}$/p' "$SCRIPT")"
EXPECTED="$(sed -n 's/^CLAUDE_KEY_FPR="\([0-9A-F]\{40\}\)"$/\1/p' "$SCRIPT")"
CLAUDE_REPO="$(sed -n 's/^CLAUDE_REPO="\(https:\/\/[a-z0-9./-]*\)"$/\1/p' "$SCRIPT")"
if [ -z "$CODE" ] || [ -z "$EXPECTED" ] || [ -z "$CLAUDE_REPO" ]; then
    echo "FAILED: couldn't find add_claude_repo, CLAUDE_KEY_FPR or CLAUDE_REPO in $SCRIPT"
    exit 1
fi
CLAUDE_KEY_FPR="$EXPECTED"
CLAUDE_KEYRING="$T/keyring.asc"
CLAUDE_SOURCES="$T/claude-desktop.list"
export TMPDIR="$T/tmp"
mkdir "$TMPDIR"

# The stubs. CURL_RC is curl's exit status; GPG_OUTPUT is what gpg lists for the key it's given.
curl() {
    [ "$4" = "$CLAUDE_REPO/key.asc" ] || bad "curl was asked for $4"
    [ "$CURL_RC" -eq 0 ] || return "$CURL_RC"
    echo the-key >"$3"
}
gpg() { printf '%s\n' "$GPG_OUTPUT"; }
install() { cp "$3" "$4"; }
apt-get() { echo "apt-get $*" >>"$T/calls"; }
eval "$CODE"

# run NAME CURL_RC GPG_OUTPUT WANTED_STATUS: adds the repository and checks what that left behind
run() {
    local status=0
    rm -f "$CLAUDE_KEYRING" "$CLAUDE_SOURCES" "$T/calls"
    CURL_RC="$2" GPG_OUTPUT="$3"
    add_claude_repo >"$T/out" 2>&1 || status=$?
    [ "$status" -eq "$4" ] || bad "$1: status $status, wanted $4"
    [ -z "$(ls -A "$TMPDIR")" ] || bad "$1: left a temp folder behind"
    if [ "$4" -eq 0 ]; then
        [ "$(cat "$CLAUDE_KEYRING" 2>/dev/null)" = the-key ] || bad "$1: the key wasn't installed"
        [ "$(cat "$CLAUDE_SOURCES" 2>/dev/null)" = "deb [arch=amd64,arm64 signed-by=$CLAUDE_KEYRING] $CLAUDE_REPO/apt/stable stable main" ] ||
            bad "$1: wrong repository line: $(cat "$CLAUDE_SOURCES" 2>/dev/null)"
        [ "$(cat "$T/calls" 2>/dev/null)" = "apt-get update" ] || bad "$1: apt-get update didn't run"
    else
        [ ! -e "$CLAUDE_KEYRING" ] || bad "$1: a refused key was installed"
        [ ! -e "$CLAUDE_SOURCES" ] || bad "$1: the repository was added with a refused key"
        [ ! -e "$T/calls" ] || bad "$1: apt-get ran with a refused key"
        grep -q "Warning: " "$T/out" || bad "$1: no warning"
    fi
}

# What gpg --show-keys --with-colons prints: a key's pub record and its fingerprint, then its uid,
# then each subkey's sub record and fingerprint
OTHER_FPR="0000000000000000000000000000000000000000"
SUB_FPR="1111111111111111111111111111111111111111"
GOOD="pub:-:4096:1:BAA929FF1A7ECACE:1700000000:::-:::scESC:::::::23::0:
fpr:::::::::$EXPECTED:
uid:-::::1700000000::0123456789ABCDEF::Anthropic::::::::::0:"
OTHER="pub:-:4096:1:0000000000000000:1700000000:::-:::scESC:::::::23::0:
fpr:::::::::$OTHER_FPR:
uid:-::::1700000000::0123456789ABCDEF::Someone else::::::::::0:"
sub() { printf 'sub:-:4096:1:%s:1700000000::::::e::::::23:\nfpr:::::::::%s:' "${1:24}" "$1"; }

run "the published key" 0 "$GOOD" 0
run "the published key with a subkey" 0 "$GOOD
$(sub "$SUB_FPR")" 0
run "another key" 0 "$OTHER" 1
run "another key, with the published one as its subkey" 0 "$OTHER
$(sub "$EXPECTED")" 1
run "the published key and another" 0 "$GOOD
$OTHER" 1
run "another key and the published one" 0 "$OTHER
$GOOD" 1
# A designated revoker's rvk record comes between a key's pub and fpr records
rvk() { printf 'rvk:::1::::::%s:80:' "$1"; }
run "the published key with a revoker" 0 "$(sed "1a\\
$(rvk "$OTHER_FPR")" <<< "$GOOD")" 0
run "the published key and another with a revoker" 0 "$GOOD
$(sed "1a\\
$(rvk "$EXPECTED")" <<< "$OTHER")" 1
run "the published key and another with no fingerprint" 0 "$GOOD
pub:-:4096:1:0000000000000000:1700000000:::-:::scESC:::::::23::0:" 1
run "the published fingerprint with no pub record" 0 "fpr:::::::::$EXPECTED:" 1
run "gpg can't read it" 0 "" 1
run "a failed download" 22 "$GOOD" 1

[ "$FAILED" -eq 0 ] && echo "Claude desktop app's repository: ok"
exit "$FAILED"
