#!/bin/bash
# show_diff (host/sandbox-git/commands.sh), which sandbox-git diff and fetch run. A file over
# DIFF_MAX_BYTES gets one line instead of its diff, by a name the VM chose, and the files after it
# still show. So do the files in a folder that has a big file's name on the other side. A file that
# was big and now isn't shows in full. Pathspec settings in the environment change nothing. A diff
# that stops early is reported. Quitting the pager early isn't.

# show_diff reads DIFF_MAX_BYTES, and calls the page and clean this test sets
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/sandbox-git"
# sandbox-git sets these, and this test checks failures itself
set +e +o pipefail

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
REAL_GIT="$(command -v git)"
WORK="$T/work"
mkdir "$WORK" "$T/repo" "$T/bin"
START="$PWD"
cd "$T/repo" || exit 1
git init -q
commit() { git add -A && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m "$1"; }
# filled BYTES LETTER: that many of LETTER
filled() { head -c "$1" /dev/zero | tr '\0' "$2"; }

printf 'a\n' >a.txt
filled 300 o >big-gone.txt
commit base
BASE="$(git rev-parse HEAD)"
printf 'b\n' >a.txt
rm big-gone.txt
filled 300 x >big.txt
filled 300 x >"line"$'\n'"break.txt"
filled 300 x >'star*.txt'
printf 'small star\n' >starX.txt
printf 'small z\n' >z.txt
commit fetched
FETCHED="$(git rev-parse HEAD)"

# shows WHAT WANT_RC: runs show_diff as sandbox-git runs it (set -e, pipefail), with its output in
# $T/out, and checks its status
shows() {
    local rc
    (set -eo pipefail; hash -r; show_diff) >"$T/out" 2>&1
    rc=$?
    [ "$rc" -eq "$2" ] || { bad "$1: show_diff exited with $rc, wanted $2"; sed 's/^/    /' "$T/out"; }
}
has() { grep -qF -- "$2" "$T/out" || bad "$1: no \"$2\" in the output"; }
lacks() { if grep -qF -- "$2" "$T/out"; then bad "$1: \"$2\" in the output"; fi; }

DIFF_MAX_BYTES=200
shows "big files left out" 0
has "a big file" "Not shown: big.txt, 0 MB. To see it: git show $FETCHED:big.txt"
has "a deleted big file is in the base" "Not shown: big-gone.txt, 0 MB, deleted. To see it: git show $BASE:big-gone.txt"
has "a line break in a name" "Not shown: line\\nbreak.txt, 0 MB."
has "a name the shell would expand" "Not shown: star*.txt, 0 MB. To see it: git show '$FETCHED:star*.txt'"
has "a small file" "+b"
has "a name the big one's * matches" "+small star"
has "a file after the big ones" "+small z"
lacks "a big file's contents" "xxxxxxxx"
lacks "a deleted big file's contents" "oooooooo"
if grep -q '^break\.txt' "$T/out"; then bad "a line break in a name started a line"; fi
lacks "a big file's diff" "diff --git a/big.txt"
lacks "a working diff" "incomplete"

# Pathspec settings in the environment change nothing: sandbox-git unsets them. With
# GIT_LITERAL_PATHSPECS, git would read :/ as a file name and show nothing. With
# GIT_ICASE_PATHSPECS, the exclude for big.txt would also hide BIG.txt. :(literal) already
# overrides GIT_GLOB_PATHSPECS and GIT_NOGLOB_PATHSPECS. BIG.txt goes in with git's plumbing, as
# macOS's file system can't hold big.txt and BIG.txt side by side.
blob="$(printf 'same name, other case\n' | git hash-object -w --stdin)"
tree="$({ git ls-tree -z "$FETCHED"; printf '100644 blob %s\tBIG.txt\0' "$blob"; } | git mktree -z)"
CASED="$(git -c user.name=t -c user.email=t@example.invalid commit-tree -p "$FETCHED" -m cased "$tree")"
for var in "" GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS; do
    (
        what="${var:-no pathspec setting}"
        [ -z "$var" ] || export "$var=1"
        # sandbox-git finds itself from $0, which may be relative to the folder the test started in
        cd "$START" || exit 1
        # shellcheck source=/dev/null
        . "$REPO_DIR/sandbox-git"
        set +e +o pipefail
        cd "$T/repo" || exit 1
        DIFF_MAX_BYTES=200
        FETCHED="$CASED"
        shows "$what" 0
        has "$what: a small file" "+b"
        has "$what: a name that differs from a big file's only in case" "+same name, other case"
        lacks "$what: a big file's contents" "xxxxxxxx"
        exit "$FAILED"
    )
    # Its status checked on its own line: on the left of ||, bash would ignore the set -e that
    # shows sets inside
    rc=$?
    [ "$rc" -eq 0 ] || FAILED=1
done

# A big file and a folder of the same name, one on each side: the folder's changes show at the end,
# but not a big file in it. A file that was big and now isn't shows in full at the end. A file that
# was small and now is big doesn't show.
filled 300 w >was-file
mkdir was-dir
printf 'inside\n' >was-dir/inside.txt
filled 300 s >shrunk.txt
printf 'was small\n' >grown.txt
commit base2
BASE="$(git rev-parse HEAD)"
rm was-file
mkdir was-file
printf 'in the new folder\n' >was-file/new.txt
filled 300 k >was-file/big.bin
rm -r was-dir
filled 300 q >was-dir
printf 'now small\n' >shrunk.txt
filled 300 g >grown.txt
commit fetched2
FETCHED="$(git rev-parse HEAD)"
shows "a file and a folder" 0
has "a big file replaced by a folder" "Not shown: was-file, 0 MB, deleted (the changes under was-file/ are at the end). To see it: git show $BASE:was-file"
has "a folder replaced by a big file" "Not shown: was-dir, 0 MB (the changes under was-dir/ are at the end). To see it: git show $FETCHED:was-dir"
has "a big file in that folder" "Not shown: was-file/big.bin, 0 MB. To see it: git show $FETCHED:was-file/big.bin"
has "the changes under folders" "The changes under the folders named at the top:"
has "a new file in a folder that was a big file" "+in the new folder"
has "a deleted file in a folder that is now a big file" "-inside"
lacks "a big file replaced by a folder: its contents" "wwwwwwww"
lacks "a folder replaced by a big file: its contents" "qqqqqqqq"
lacks "a big file in that folder: its contents" "kkkkkkkk"
has "a file that was big" "Not shown: the old shrunk.txt, 0 MB (the new one is in full at the end). To see it: git show $BASE:shrunk.txt"
has "a file that was big: the heading" "The new versions named at the top, in full"
has "a file that was big: its new contents" "+now small"
lacks "a file that was big: its old contents" "ssssssss"
has "a file that is now big" "Not shown: grown.txt, 0 MB. To see it: git show $FETCHED:grown.txt"
lacks "a file that is now big: its new contents" "gggggggg"
lacks "a file that is now big: its old contents" "was small"
lacks "a file and a folder" "incomplete"

# A pager quit early, with any status, isn't a failure, even when there's more to show
DIFF_MAX_BYTES=50000000
page() { head -n 1 >/dev/null; return 3; }
filled 200000 y >medium.txt
commit medium
FETCHED="$(git rev-parse HEAD)"
shows "a pager quit early" 0
lacks "a pager quit early" "incomplete"
eval "$(sed -n '/^page() {$/,/^}$/p' "$REPO_DIR/host/sandbox-git/helpers.sh")"

# git stopping halfway is reported. git can only get SIGPIPE (141) if clean failed, so that alone isn't.
cat >"$T/bin/git" <<STUB
#!/bin/sh
case " \$* " in
  *" diff --text "*) echo 'diff --git a/a.txt b/a.txt'; echo 'fatal: unable to generate diff' >&2; exit \$GIT_RC ;;
esac
exec "$REAL_GIT" "\$@"
STUB
chmod +x "$T/bin/git"
PATH="$T/bin:$PATH"
export GIT_RC=128
shows "git failed" 1
has "git failed" "The diff is incomplete"
GIT_RC=141
shows "git got SIGPIPE" 0
lacks "git got SIGPIPE" "incomplete"
PATH="${PATH#"$T/bin:"}"

# So is clean failing
clean() { cat >/dev/null; return 1; }
shows "clean failed" 1
has "clean failed" "The diff is incomplete"

[ "$FAILED" -eq 0 ] || exit 1
echo "sandbox-git diff: ok"
exit 0
