#!/bin/bash
# Checks that a refactor only moved code around: loads setup.sh's host files (once with each
# backend) and sandbox-git, as committed at REF and as they are now in this folder, and compares
# every function, variable and shell option they define. Prints the differences, if any.
#
# Usage: tests/same-functions.sh [REF]     (REF defaults to HEAD: compares your uncommitted changes)
# Exit status: 0 = the same; 1 = different.

set -euo pipefail

REF="${1:-HEAD}"
REPO="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
PARTS="setup setup+linux setup+mac sandbox-git"

# dump DIR PART: what PART of the repo copy in DIR defines, with DIR written as @DIR@. Each runs in
# a clean bash (no profile, no environment but HOME and PATH), from /, so nothing else differs.
# shellcheck disable=SC2016  # the $s are for the inner bash
dump() {
    env -i HOME="$HOME" PATH="$PATH" bash --noprofile --norc -c '
        dir="$1"; part="$2"
        cd /
        before="$(compgen -v | sort)"
        case "$part" in
          setup*)
            set -euo pipefail                   # as setup.sh does before it sources host/common.sh
            REPO_DIR="$dir"
            . "$dir/host/common.sh"
            case "$part" in
              *+linux) . "$dir/host/linux.sh" ;;
              *+mac)   . "$dir/host/mac.sh" ;;
            esac
            ;;
          sandbox-git) . "$dir/sandbox-git" ;;
        esac
        declare -f
        comm -13 <(printf "%s\n" "$before") <(compgen -v | sort) |
            grep -vxE "before|dir|part|BASH_[A-Z_]*|_" |
            while IFS= read -r name; do declare -p "$name"; done
        set +o
        shopt -p
    ' bash "$1" "$2" | sed "s|$1|@DIR@|g"
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/same-functions.XXXXXX")"
# Its real path (macOS's TMPDIR is behind a symlink), as the scripts find theirs with pwd -P
WORK="$(CDPATH='' cd -P -- "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/old"
git -C "$REPO" archive "$REF" | tar -x -C "$WORK/old"

status=0
for part in $PARTS; do
    dump "$WORK/old" "$part" > "$WORK/old.$part"
    dump "$REPO" "$part" > "$WORK/new.$part"
    if diff -u "$WORK/old.$part" "$WORK/new.$part" > "$WORK/diff.$part"; then
        echo "same:      $part ($(grep -c '^[a-zA-Z_][a-zA-Z0-9_]* () *$' "$WORK/new.$part") functions)"
    else
        echo "DIFFERENT: $part (- $REF, + now)"
        cat "$WORK/diff.$part"
        status=1
    fi
done
exit "$status"
