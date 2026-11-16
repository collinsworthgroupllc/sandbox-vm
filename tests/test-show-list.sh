#!/bin/bash
# When fetch shortens a list on screen, the full list is in a file. show_list prints at most LIMIT
# lines under each heading, then says how many more there are and which file has them. big_files,
# which writes one of those files, lists every big file. (review.txt and the semgrep list are tested
# in test_export.py and test-fetch.sh.)
#
# Sources sandbox-git for its functions, with HOME set to a temp folder first.

# sandbox-git, which ShellCheck doesn't follow here, sets these
# shellcheck disable=SC2034,SC2154

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
export HOME="$T/home"
mkdir -p "$HOME"

# shellcheck source=/dev/null
. "$REPO_DIR/sandbox-git"
# sandbox-git sets these, and this test checks failures itself
set +e +o pipefail
trap 'rm -rf "$T"' EXIT

# shown FILE LIMIT: what show_list prints
shown() { show_list "$1" "$2"; }

# --- A list with headings, as review.txt is ---
{
    echo "  scripts:"
    for n in 1 2 3 4 5; do echo "      A s$n.sh"; done
    echo "  binary files:"
    for n in 1 2; do echo "      A b$n.bin"; done
} >"$T/review.txt"
out="$(shown "$T/review.txt" 3)"
want="  scripts:
      A s1.sh
      A s2.sh
      A s3.sh
      ... and 2 more, in review.txt
  binary files:
      A b1.bin
      A b2.bin"
[ "$out" = "$want" ] || bad "headings: each one should have its own count. Got:
$out"
[ "$(shown "$T/review.txt" 5)" = "$(cat "$T/review.txt")" ] || bad "a list at its limit should be shown whole"

# --- A list without headings ---
printf 'one\ntwo\nthree\n' >"$T/plain.txt"
[ "$(shown "$T/plain.txt" 2)" = "one
two
... and 1 more, in plain.txt" ] || bad "a list without headings: $(shown "$T/plain.txt" 2)"
: >"$T/empty.txt"
[ -z "$(shown "$T/empty.txt" 2)" ] || bad "an empty list printed something"

# --- big_files lists every big file, in full ---
mkdir -p "$T/files/tree/src" "$T/files/collision-1"
for n in $(seq -w 1 25); do printf 'more than ten bytes\n' >"$T/files/tree/src/big$n.bin"; done
printf 'small\n' >"$T/files/tree/src/small.txt"
printf 'more than ten bytes\n' >"$T/files/collision-1/clash.bin"
big_files "$T/files" 10 >"$T/big-files.txt"
[ "$(grep -c '^src/big[0-9]*\.bin (0 MB)$' "$T/big-files.txt")" -eq 25 ] || bad "big_files didn't list all 25 big files"
grep -qx 'clash.bin (0 MB)' "$T/big-files.txt" || bad "big_files didn't take collision-1/ off a path"
grep -q small "$T/big-files.txt" && bad "big_files listed a small file"
[ "$(shown "$T/big-files.txt" 20 | tail -n 1)" = "... and 6 more, in big-files.txt" ] ||
    bad "the big files on screen: $(shown "$T/big-files.txt" 20 | tail -n 1)"

[ "$FAILED" -eq 0 ] && echo "lists shortened on screen: ok"
exit "$FAILED"
