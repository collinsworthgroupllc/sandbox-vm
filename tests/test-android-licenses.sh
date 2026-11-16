#!/bin/bash
# With --android, the VM accepts Google's Android SDK licenses for you: setup.sh's summary says so
# before you agree to create the VM, and the install accepts only the licenses of what it installs,
# then lists them.
#
# dev-tools-android.sh belongs in the VM, so it's only read here. The summary comes from setup.sh's
# libraries, which only define functions.

# The libraries, which ShellCheck doesn't follow here, read these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
ANDROID_SCRIPT="$REPO_DIR/vm/dev-tools-android.sh"

# --- The install: no blanket acceptance, and each install answers its own license questions ---
code="$(grep -vE '^[[:space:]]*#' "$ANDROID_SCRIPT")"
grep -q -- '--licenses' <<< "$code" && bad "dev-tools-android.sh accepts every license (sdkmanager --licenses)"
installs="$(grep -iE 'sdkmanager.* --install ' <<< "$code")"
[ "$(grep -c . <<< "$installs")" -eq 2 ] || bad "expected the bootstrap and the SDK installs: $installs"
grep -v -E -- '--install .*< <\(yes\)$' <<< "$installs" | grep -q . &&
    bad "an sdkmanager --install doesn't answer its own license questions: $installs"
grep -q 'licenses" -type f' <<< "$code" || bad "dev-tools-android.sh doesn't list the licenses it accepted"

# --- The summary says so, before you agree ---
# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
row() { printf '%s: %s\n' "$1" "$2"; }
TOOLS_CHOSEN=(ANDROID) ANDROID_CAVEAT="" ANDROID=true
case "$(show_tools_row)" in
    *"Licenses: "*"accepts Google's licenses"*"https://developer.android.com/studio/terms"*) ;;
    *) bad "with --android, the summary doesn't say the licenses are accepted: $(show_tools_row)" ;;
esac
TOOLS_CHOSEN=() ANDROID=false
case "$(show_tools_row)" in *Licenses*) bad "without --android, the summary mentions licenses" ;; esac

[ "$FAILED" -eq 0 ] && echo "Android licenses: ok"
exit "$FAILED"
