#!/bin/bash
# Tests what tests/check.sh reports, so that a test that couldn't run is never counted as a pass. Runs
# the real check.sh in a small repo of stand-in tests, with a stand-in shellcheck, and checks that
# the real tests skip the way it expects.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# For stub_scanners only: this test doesn't read the flag list
# shellcheck source=tests/stub-scanners.sh disable=SC2034
. "$REPO_DIR/tests/stub-scanners.sh"

mkdir -p "$T/bin" "$T/repo/tests"
stub_scanners "$T/bin" "$T/calls"
cp "$REPO_DIR/tests/check.sh" "$REPO_DIR/tests/shell-files.sh" "$T/repo/tests/"
git -C "$T/repo" init -q
printf '#!/bin/bash\nexit 0\n' >"$T/repo/tests/test-two.sh"

# stand_ins STATUS LINE: test-one.sh exits with STATUS, and a Python test runs LINE
stand_ins() {
    printf '#!/bin/bash\nexit %s\n' "$1" >"$T/repo/tests/test-one.sh"
    printf 'import unittest\n\n\nclass OneTest(unittest.TestCase):\n    def test_it(self):\n        %s\n' "$2" \
        >"$T/repo/tests/test_one.py"
}
PY_PASS='pass'
PY_SKIP='self.skipTest("this machine can'"'"'t")'
PY_FAIL='self.fail("no")'

# check NAME WANT TEXT...: check.sh must exit with WANT and print every TEXT, as a whole line
check() {
    local name="$1" want="$2" rc text
    shift 2
    PATH="$T/bin:$PATH" "$BASH" "$T/repo/tests/check.sh" >"$T/out" 2>&1 </dev/null
    rc=$?
    [ "$rc" -eq "$want" ] || bad "$name: exit status $rc, wanted $want"
    for text in "$@"; do
        grep -qxF -- "$text" "$T/out" || bad "$name: no line \"$text\" in: $(tail -n 4 "$T/out")"
    done
    if [ "$want" -eq 0 ]; then
        grep -qx 'ok:     tests/test-two.sh' "$T/out" || bad "$name: the other test didn't run"
    fi
}

# Says all passed only if everything ran
all_passed() {
    if grep -qx 'All checks passed.' "$T/out"; then
        [ "$1" = yes ] || bad "$2: it said all checks passed"
    else
        [ "$1" = no ] || bad "$2: it didn't say all checks passed"
    fi
}

stand_ins 0 "$PY_PASS"
check "everything passes" 0 "ok:     tests/test-one.sh"
all_passed yes "everything passes"

stand_ins 77 "$PY_PASS"
check "a test that skips" 0 "SKIPPED: tests/test-one.sh" "All checks that ran passed, but these were skipped:" \
    "  tests/test-one.sh"
all_passed no "a test that skips"
if grep -qx 'ok:     tests/test-one.sh' "$T/out"; then bad "a test that skipped was also ok"; fi

stand_ins 0 "$PY_SKIP"
check "a Python test that skips" 0 "All checks that ran passed, but these were skipped:" \
    "SKIPPED: 1 of the Python tests (to see which: python3 -m unittest discover -v -s tests)"
all_passed no "a Python test that skips"

stand_ins 1 "$PY_PASS"
check "a test that fails" 1 "FAILED: tests/test-one.sh" "Failed: tests/test-one.sh"
all_passed no "a test that fails"

stand_ins 78 "$PY_PASS"
check "any other status is a failure" 1 "FAILED: tests/test-one.sh"

stand_ins 0 "$PY_FAIL"
check "a Python test that fails" 1 "FAILED: Python tests (tests/test_*.py)"
all_passed no "a Python test that fails"

stand_ins 77 "$PY_FAIL"
check "a failure and a skip" 1 "Skipped too:" "  tests/test-one.sh"
if grep -q 'All checks that ran passed' "$T/out"; then bad "a failure and a skip: it said they passed"; fi

# --- The real tests ---
# A skip that exits 0 would look like a pass
wrong="$(cd "$REPO_DIR" && awk 'before ~ /echo "skipped: / && $0 !~ /exit 77/ { print FILENAME ":" FNR } { before = $0 }' tests/*.sh)"
[ -z "$wrong" ] || bad "a skip must exit 77, at: $wrong"

# test-locale.sh runs what it can before it says it skipped the rest
printf '#!/bin/sh\n' >"$T/bin/locale"
chmod +x "$T/bin/locale"
PATH="$T/bin:$PATH" "$BASH" "$REPO_DIR/tests/test-locale.sh" >"$T/out" 2>&1 </dev/null
rc=$?
[ "$rc" -eq 77 ] || bad "test-locale.sh with no UTF-8 locale: exit status $rc, wanted 77"

[ "$FAILED" -eq 0 ] && echo "check.sh's report: ok"
exit "$FAILED"
