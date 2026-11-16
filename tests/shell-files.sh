#!/bin/bash
# Prints the repo's shell scripts, one per line, as paths from the repo's top folder. These are its
# files (committed or not; not ignored ones) that are shell by name (.sh, .bash), by #!, or by a first
# line "# shellcheck shell=bash" (the files other scripts source). tests/check.sh runs ShellCheck on
# them, and tests that must read all the shell code take their list from here.
#
# Usage: tests/shell-files.sh
# Exit status: 0, or 1 if git can't list the files.

set -uo pipefail
CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." || exit 1

git ls-files --cached --others --exclude-standard | while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "$f" in
      *.py) continue ;;
      *.sh|*.bash) echo "$f"; continue ;;
    esac
    case "$(head -n 1 "$f" 2>/dev/null | tr -d '\000')" in
      '#!/bin/bash'*|'#!/usr/bin/env bash'*|'#!/bin/sh'*|'# shellcheck shell=bash'*) echo "$f" ;;
    esac
done
