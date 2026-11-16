#!/bin/bash
# The repo's checks, run on this computer: ShellCheck on every shell file, the Python files' syntax
# (as macOS's Python 3.9 reads it, too), and the tests in tests/. Run it after changing the repo,
# before setup.sh. After a change that should only move code: tests/same-functions.sh REF. In a new
# VM, verify-vm checks the VM itself.
#
# A test that can't run on this computer exits with 77, and it's listed as skipped. The last line says
# "All checks passed." only if everything ran. Skips still exit 0: a test this computer can't run
# hasn't failed. A missing shellcheck does fail the run, as every shell file needs it.
#
# Usage: tests/check.sh
# Needs: shellcheck (Ubuntu: sudo apt install shellcheck; macOS: brew install shellcheck), python3,
# and a git clone of the repo (it lists the files with git)

set -uo pipefail
# The checks and tests run with /bin/bash, which setup.sh and sandbox-git use (bash 3.2 on a Mac),
# not with whichever bash is first on PATH (often Homebrew's on a Mac). Without /bin/bash, they run
# with this bash, and the line below says which.
if [ "${BASH:-}" != /bin/bash ] && [ -x /bin/bash ]; then
    exec /bin/bash "$0" "$@"
fi
CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." || exit 1
echo "Running the checks with $BASH $BASH_VERSION"
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "tests/check.sh needs a git clone of the repo: it lists the files with git. Clone it with git clone." >&2
    exit 1
fi

FAILED=""
SKIPPED=""
result() {   # result NAME STATUS
    case "$2" in
        0) echo "ok:     $1" ;;
        77) echo "SKIPPED: $1"; SKIPPED="$SKIPPED  $1"$'\n' ;;
        *) echo "FAILED: $1"; FAILED="$FAILED $1" ;;
    esac
}

# The repo's shell scripts (tests/shell-files.sh says which files those are) and its Python files
# (committed or not; not ignored ones)
SHELL_FILES=()
while IFS= read -r f; do SHELL_FILES+=("$f"); done < <("$BASH" tests/shell-files.sh)
PY_FILES=()
while IFS= read -r f; do
    [ -f "$f" ] && PY_FILES+=("$f")
done < <(git ls-files --cached --others --exclude-standard -- '*.py')

# A file another script sources (named by a "# shellcheck source=" line) is checked as part of that
# script, with -a (--check-sourced): on its own, ShellCheck would see the variables it shares with
# the script's other parts as unused or unset.
SOURCED="$(sed -n -E 's/^[[:space:]]*# shellcheck (.* )?source=([^ ]+).*/\2/p' "${SHELL_FILES[@]}" | sort -u)"
ROOTS=()
for f in "${SHELL_FILES[@]}"; do
    printf '%s\n' "$SOURCED" | grep -qxF "$f" || ROOTS+=("$f")
done
# A sourced file that isn't committed passes here but is missing from every other copy of the repo
UNTRACKED=""
for f in $SOURCED; do
    [ "$f" = /dev/null ] || git ls-files --error-unmatch -- "$f" >/dev/null 2>&1 || UNTRACKED="$UNTRACKED $f"
done
if [ -z "$UNTRACKED" ]; then
    result "every sourced file is committed" 0
else
    echo "Sourced but not committed (git add them):$UNTRACKED"
    result "every sourced file is committed" 1
fi

if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -a "${ROOTS[@]}"
    result "shellcheck (${#SHELL_FILES[@]} files, through ${#ROOTS[@]} scripts)" $?
else
    echo "FAILED: shellcheck isn't installed (Ubuntu: sudo apt install shellcheck; macOS: brew install shellcheck)"
    FAILED="$FAILED shellcheck"
fi

# The Python must also run on macOS's Python 3.9. A newer python3 only approximates 3.9's syntax
# (feature_version), so python3.9 checks it too when it's installed; on macOS, python3 is 3.9.
PY_CHECK='
import ast, sys
bad = 0
for path in sys.argv[1:]:
    try:
        ast.parse(open(path).read(), path, feature_version=(3, 9))
    except SyntaxError as e:
        print("%s:%s: %s" % (path, e.lineno, e.msg))
        bad = 1
sys.exit(bad)
'
for py in python3 python3.9; do
    command -v "$py" >/dev/null 2>&1 || continue
    "$py" -I -c "$PY_CHECK" "${PY_FILES[@]}"
    result "Python syntax for 3.9, read by $("$py" -c 'import platform; print(platform.python_version())') (${#PY_FILES[@]} files)" $?
done

if out="$(python3 -I -B -m unittest discover -s tests 2>&1)"; then
    result "Python tests (tests/test_*.py: $(printf '%s\n' "$out" | grep -E '^Ran ' || echo none))" 0
    skipped="$(printf '%s\n' "$out" | sed -n 's/^OK .*skipped=\([0-9]*\).*/\1/p')"
    if [ -n "$skipped" ]; then
        result "$skipped of the Python tests (to see which: python3 -m unittest discover -v -s tests)" 77
    fi
else
    printf '%s\n' "$out"
    result "Python tests (tests/test_*.py)" 1
fi

for t in tests/test-*.sh; do
    [ -e "$t" ] || continue
    "$BASH" "$t"
    result "$t" $?
done

echo
if [ -n "$FAILED" ]; then
    echo "Failed:$FAILED"
    [ -z "$SKIPPED" ] || printf 'Skipped too:\n%s' "$SKIPPED"
    exit 1
fi
if [ -n "$SKIPPED" ]; then
    printf 'All checks that ran passed, but these were skipped:\n%s' "$SKIPPED"
    exit 0
fi
echo "All checks passed."
