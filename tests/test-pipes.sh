#!/bin/bash
# Keeps pipes into readers that stop early out of the scripts that run under pipefail: grep -q and
# grep -m, awk with exit, sed with q. Such a reader can stop while the command feeding it is still
# writing, which kills that command for writing to a closed pipe, and pipefail then fails the whole
# pipe, though the reader found what it needed. Collect the output first, or read a variable with
# <<<: see host/mac/dns-forwarder.sh.
#
# head stops early too, but it's left out. Each writer feeding it in these scripts is small (a few
# lines, written at once), handles a closed pipe (as host/sandbox-git/clean.py does for fetch's
# reports), or has its own status checked. Output the VM wrote can be any size, so read that from
# its file without a pipe, as cmd_init does for the DIR= line. A new head needs the same care.
#
# This only reads the scripts, so it also covers those that can't run on this computer.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

# piped FILE...: prints, as FILE:LINE:TEXT, each pipe into a reader that can stop early: grep -q (or
# --quiet), grep -m (--max-count), awk whose script has exit, sed whose script has q. An awk or sed
# script can go on over several lines; sed's s/// and y/// are taken out first, so a q in a pattern
# doesn't count. Also each pipe into a function in EARLY, which reads its stdin that way. Leaves out
# comments, and pipes inside sh -c '...': a new shell starts without pipefail.
piped() {
    python3 -I - "$@" <<'PY'
import re, sys
EARLY = ["mac_first_ipv4"]  # host/mac/vm-ipv4.sh: awk with exit
READER = re.compile(r"\|\s*(grep|awk|sed|%s)\b" % "|".join(EARLY))
SED_REPLACE = re.compile(r"[sy](.)(?:(?!\1).)*\1(?:(?!\1).)*\1[a-zA-Z0-9]*")
for path in sys.argv[1:]:
    lines = open(path, errors="replace").read().split("\n")
    for n, line in enumerate(lines, 1):
        if line.lstrip().startswith("#"):
            continue
        for m in READER.finditer(line):
            if re.search(r"sh -c '[^']*$", line[:m.start()]):
                continue
            reader, rest = m.group(1), line[m.end():]
            if reader in EARLY:
                early = True
            elif reader == "grep":
                # Options end at --; after it, -m or -q is a pattern
                args = re.split(r"[|;)]", rest, maxsplit=1)[0].split(" -- ", 1)[0]
                early = re.search(r"(^|\s)(-[a-zA-Z]*q|--quiet|-[a-zA-Z]*m(\d|\s|$)|--max-count)", args)
            else:
                # The script: the first quoted argument, which may end on a later line
                quote = rest.find("'")
                if quote < 0:
                    script = rest.split("|", 1)[0]
                else:
                    text = rest[quote + 1:] + "\n" + "\n".join(lines[n:n + 60])
                    script = text.split("'", 1)[0]
                if reader == "awk":
                    early = re.search(r"\bexit\b", script)
                else:
                    early = re.search(r"(^|[;}\s0-9$/])q(\s|;|}|$|\d)", SED_REPLACE.sub("", script))
            if early:
                print("%s:%d:%s" % (path, n, line))
                break
PY
}

# It has to find what it's looking for, and only that
cat >"$T/found" <<'EOF'
ifconfig | grep -q "inet"
if ! list|grep -qx "$name"; then
list | grep -E -q name
list 2>&1 | grep --quiet name
sh -c 'list' | grep -q name
list | grep -m 1 name
list | grep --max-count=1 name
scutil --dns | awk '/x/ { exit }'
scutil --dns | awk '
    /scoped/ { exit }
    { print }'
list | sed -n '1p;q'
list | sed 5q
list | sed '/stop/q'
"$UTMCTL" ip-address "$1" 2>/dev/null | mac_first_ipv4
EOF
cat >"$T/not-found" <<'EOF'
grep -q name <<< "$list"
# list | grep -q name
list | grep -c name
list | grep -v q
grep -q name file | sort
sh -c 'list | grep -q name'
list | awk '{ print $1 }'
awk '{ print; exit }' <<< "$list"
list | sed -n 's/q/x/p'
list | sed 's/quit/stop/'
list | grep -c -- -m
addr="$(mac_first_ipv4 <<< "$out")"
EOF
[ "$(piped "$T/found" | wc -l)" -eq 13 ] || bad "it missed some of: $(cat "$T/found"); found: $(piped "$T/found")"
wrong="$(piped "$T/not-found" | grep -v 'grep -q name file')"
[ -z "$wrong" ] || bad "it matched: $wrong"

# A file that sets pipefail, or that one sources (they're marked "# shellcheck shell=bash")
scripts="$(git grep --untracked -lE 'set -[a-z]*o pipefail|^# shellcheck shell=bash' -- . ':!tests' ':!docs' ':!*.md')"
[ -n "$scripts" ] || bad "no scripts to look at"
# shellcheck disable=SC2086  # one file per word: the repo's paths have no spaces
found="$(piped $scripts)"
if [ -n "$found" ]; then
    echo "FAILED: under pipefail, a reader that stops early can fail these pipes. Collect the output first:"
    printf '%s\n' "$found"
    FAILED=1
fi

[ "$FAILED" -eq 0 ] && echo "pipes into readers that stop early: ok"
exit "$FAILED"
