#!/bin/bash
# The contract between setup.sh's shared code and its Linux and Mac backends: every backend_ function
# the shared code calls is defined by both, nothing else is called backend_, and
# docs/how-it-works.md lists them all. Mac code can't run on a Linux host, so this is what catches a
# function missing on one side.
#
# Only reads the code: nothing is run.

# The single quotes hold patterns, some with a literal backtick
# shellcheck disable=SC2016

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
cd "$REPO_DIR" || exit 1
DOC=docs/how-it-works.md
# The one function a backend may leave out: --storage exists only on Linux
OPTIONAL=backend_storage_has_vm_files

shared() { cat host/common.sh host/common/*.sh | grep -vE '^[[:space:]]*#'; }
linux() { cat host/linux.sh host/linux/*.sh; }
mac() { cat host/mac.sh host/mac/*.sh; }
# defines FUNCTION: exit status from the backend on stdin defining it
defines() { grep -qE "^$1\(\)"; }

# What the shared code calls. backend_file is the shared code's own: it picks the backend.
CALLED="$(shared | grep -oE '\bbackend_[a-z_]+' | sort -u | grep -v '^backend_file$')"
[ -n "$CALLED" ] || bad "found no backend_ calls in the shared code"

# The section of the doc that lists them
SECTION="$(sed -n '/^### What a backend provides$/,/^## /p' "$DOC")"
[ -n "$SECTION" ] || bad "$DOC has no section \"What a backend provides\""
DOCUMENTED="$(printf '%s\n' "$SECTION" | grep -oE '`backend_[a-z_]+' | tr -d '`' | sort -u)"

for name in $CALLED; do
    linux | defines "$name" || bad "the Linux backend doesn't define $name"
    if [ "$name" != "$OPTIONAL" ]; then
        mac | defines "$name" || bad "the Mac backend doesn't define $name"
    fi
    printf '%s\n' "$DOCUMENTED" | grep -qx "$name" || bad "$DOC doesn't list $name"
done

# Nothing else is called backend_: a function only one side's own code calls is private to it
for name in $( { linux; mac; } | grep -oE '^backend_[a-z_]+' | sort -u); do
    printf '%s\n' "$CALLED" | grep -qx "$name" ||
        bad "$name isn't called by the shared code, so it should be named linux_ or mac_"
done

# The list has nothing left over
for name in $DOCUMENTED; do
    printf '%s\n' "$CALLED" | grep -qx "$name" || bad "$DOC lists $name, which the shared code doesn't call"
done

# Only the optional function is checked for before it's called: a check for one that both backends
# always define has a fallback that can never run
for name in $(shared | grep -oE 'type backend_[a-z_]+' | sed 's/^type //' | sort -u); do
    [ "$name" = "$OPTIONAL" ] || bad "the shared code checks for $name, which isn't optional"
done

# The globals the doc says a backend sets: both must set them
GLOBALS="$(printf '%s\n' "$SECTION" | sed -n '/^Globals /,$p' | grep -oE '`[A-Z][A-Z0-9_]+`' | tr -d '`' | sort -u)"
[ -n "$GLOBALS" ] || bad "$DOC lists no globals"
for name in $GLOBALS; do
    case "$name" in
        # Optional: the shared code gives them defaults
        BACKEND_FILES|HOST_OS_DESC|RAM_FREE_SOFT|VM_START_PROBLEM) continue ;;
    esac
    linux | grep -qE "^[[:space:]]*$name=|[;[:space:]]$name=" || bad "the Linux backend doesn't set $name"
    mac | grep -qE "^[[:space:]]*$name=|[;[:space:]]$name=" || bad "the Mac backend doesn't set $name"
done

[ "$FAILED" -eq 0 ] && echo "backend interface: ok"
exit "$FAILED"
