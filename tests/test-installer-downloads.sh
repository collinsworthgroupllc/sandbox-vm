#!/bin/bash
# The dev-tools scripts must save a vendor's install script before running it: piped to bash, a
# download that stops partway has already run whatever arrived.
#
# Those scripts belong in the VM, so this never runs them, and neither should any test on a host.
# It copies out only their download and run lines, which must match a strict pattern, and runs those
# with curl, bash and sh replaced by shell functions. Nothing is downloaded or installed, and nothing
# outside a temp folder is touched.
#
# It checks each vm/dev-tools-*.sh with a line that starts with curl and saves an install script.
# nvm's installer in dev-tools-user.sh is saved inside an if, and checked against a SHA-256 before
# it runs. This test doesn't cover that.

# The eval, which ShellCheck doesn't follow, calls the curl, bash and sh functions and reads WORK_DIR,
# and the single quotes hold a pattern
# shellcheck disable=SC2016,SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# install_lines SCRIPT: vm/SCRIPT's lines that save an install script from a plain https URL and run
# it with bash or sh. The run may set variables first, to plain words or $NAME. Nothing else can
# match: no other command, and no other shell syntax.
install_lines() {
    grep -E '^[[:space:]]*(curl -fsSL -o "\$WORK_DIR/[a-z-]*install\.sh" "?https://[A-Za-z0-9./?=_-]*"?|([A-Z_]+=[A-Za-z0-9_/.:$"]* )*(ba)?sh "\$WORK_DIR/[a-z-]*install\.sh")$' \
        "$REPO_DIR/vm/$1"
}

# run_lines LINES CURL_RC: runs LINES under set -e, as the dev-tools scripts do, with curl exiting
# CURL_RC as a dropped connection would. Prints "ran" if they got as far as running the script.
run_lines() {
    (
        # Names that a run's variables read, such as GROK_BIN, are unset here
        set -e +u
        WORK_DIR="$T"
        curl() { return "$CURL_RC"; }
        bash() { echo ran; }
        sh() { echo ran; }
        CURL_RC="$2"
        eval "$1"
    )
}

checked=0
for path in "$REPO_DIR"/vm/dev-tools-*.sh; do
    script="${path##*/}"
    grep -q '^[[:space:]]*curl .*-o "\$WORK_DIR/[a-z-]*install\.sh"' "$path" || continue
    checked=$((checked + 1))
    lines="$(install_lines "$script")"
    if [ "$(printf '%s\n' "$lines" | grep -c '[^[:space:]]')" -ne 2 ]; then
        bad "$script doesn't save its install script and then run it"
        continue
    fi
    # Not inside the tests below: bash ignores set -e in anything to the left of ||
    stopped="$(run_lines "$lines" 18)"
    finished="$(run_lines "$lines" 0)"
    [ "$stopped" != ran ] || bad "$script ran a download that stopped partway"
    [ "$finished" = ran ] || bad "$script didn't run the install script it saved"
done
[ "$checked" -gt 0 ] || bad "found no dev-tools script that saves an install script"

if grep -rnIE '(curl|wget)[^|#]*\|[[:space:]]*(sudo[[:space:]]+)?(ba)?sh\b' \
    "$REPO_DIR/vm" "$REPO_DIR/host" "$REPO_DIR"/*.sh; then
    bad "an install script is piped to a shell"
fi

[ "$FAILED" -eq 0 ] && echo "install scripts: ok"
exit "$FAILED"
