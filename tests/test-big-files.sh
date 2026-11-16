#!/bin/bash
# big_files (host/sandbox-git/scan.sh) lists the files too big for semgrep, and scan-summary.py
# the files semgrep couldn't fully read, by names the VM chose. In both lists a line break in a name
# can't start a line of its own, and a name that isn't UTF-8 can't stop fetch in a strict UTF-8
# locale. tests/test-fetch.sh tests the second list through fetch, without a name that isn't UTF-8.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/sandbox-git"
# sandbox-git sets these, and this test checks failures itself
set +e +o pipefail

mkdir -p "$T/files/tree"
# A Mac's disk refuses a name that isn't UTF-8, so there the list has no such name
bad_name=yes
{ printf 'over 5 bytes\n' >"$T/files/tree/bad"$'\377'".txt"; } 2>/dev/null || bad_name=""
for name in "line"$'\n'"break.txt" "cr"$'\r'".txt" plain.txt; do
    printf 'over 5 bytes\n' >"$T/files/tree/$name"
done
printf 'x\n' >"$T/files/tree/small.txt"
WANT='cr\r.txt (0 MB)
line\nbreak.txt (0 MB)
plain.txt (0 MB)'
[ -z "$bad_name" ] || WANT="bad?.txt (0 MB)
$WANT"

# lists LOCALE: big_files, run as fetch runs it (set -e, pipefail), must list the big files
lists() {
    local out rc
    out="$(export LC_ALL="$1"; set -euo pipefail; big_files "$T/files" 5 2>&1)"
    rc=$?
    [ "$rc" -eq 0 ] || bad "in the $1 locale, big_files failed ($rc): $out"
    [ "$out" = "$WANT" ] || bad "in the $1 locale, big_files listed: $out"
}

# unread LOCALE: scan-summary.py, run as fetch runs it, must list the files in a report. JSON can
# give a name that isn't UTF-8 as a lone surrogate (\udcff) or as the raw byte.
printf '%s' '{"errors": [{"type": "Syntax error", "path": "/s/tree/bad\udcff.js"},
    {"type": "Syntax error", "path": "/s/tree/raw'$'\377''.js"}, {"type": "Timeout", "path": "/s/tree/cr\r.js"},
    {"type": "Syntax error", "path": "/s/tree/line\nbreak.js"}]}' >"$T/semgrep.json"
UNREAD_WANT='bad?.js (Syntax error)
cr\r.js (Timeout)
line\nbreak.js (Syntax error)
raw'$'\xef\xbf\xbd''.js (Syntax error)'
: >"$T/unchanged"
unread() {
    local out rc
    rm -rf "$T/summary" && mkdir "$T/summary"
    out="$(set -euo pipefail
        LC_ALL="$1" python3 -I "$SANDBOX_GIT_LIB/scan-summary.py" semgrep "$T/semgrep.json" "$T/summary" /s \
            "$T/unchanged" >/dev/null
        LC_ALL="$1" clean <"$T/summary/semgrep-unread.txt" 2>&1)"
    rc=$?
    [ "$rc" -eq 0 ] || bad "in the $1 locale, scan-summary.py failed ($rc): $out"
    [ "$out" = "$UNREAD_WANT" ] || bad "in the $1 locale, scan-summary.py listed: $out"
}

lists C
unread C

# A locale where Python's output is strict UTF-8, as en_US.UTF-8 is on Linux (C.UTF-8 isn't)
strict=""
for locale in en_US.UTF-8 en_GB.UTF-8 de_DE.UTF-8; do
    if LC_ALL="$locale" python3 -I -c 'import sys; sys.exit(sys.stdout.errors != "strict")' 2>/dev/null; then
        strict="$locale"
        break
    fi
done
if [ -n "$strict" ]; then
    [ -z "$bad_name" ] || lists "$strict"
    unread "$strict"
fi

[ "$FAILED" -eq 0 ] || exit 1
if [ -z "$bad_name" ]; then
    # export.py can't copy such a name to this disk either, so big_files never sees one here
    echo "big files list: ok (this disk refuses names that aren't UTF-8, as a Mac's does)"
    exit 0
fi
if [ -z "$strict" ]; then
    echo "skipped: no strict UTF-8 locale here (en_US.UTF-8 and the like), so names that aren't UTF-8 were tried in the C locale only"
    exit 77
fi
echo "big files list: ok"
exit 0
