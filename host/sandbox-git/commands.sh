# shellcheck shell=bash
# The commands init, push, remove and diff.
# Part of sandbox-git, which sources it.

cmd_init() {
    local dir="${1:-}" branch existing_dir url vm_dir name home="${HOME%/}" git_name git_email
    branch="$(current_branch)" ||
        die "You're not on a branch (detached HEAD). Check out the branch the agent should work on, then run init."
    git rev-parse -q --verify HEAD >/dev/null || die "This repo has no commits yet. Make one, then run init."
    load_remote
    resolve_address

    # The folder: DIR, else the one the remote already points at (rerunning init), else
    # ~/development/<repo>.
    if [ -n "$dir" ]; then
        # An unquoted ~/x was already expanded by this host's shell; sb-agent's home is meant.
        if [ -n "$home" ]; then
            # shellcheck disable=SC2088  # a literal ~, expanded in the VM
            case "$dir" in "$home"/*) dir="~/${dir#"$home"/}"; note "Taking $1 as $dir in the VM." ;; esac
        fi
        dir="$(normalize_vm_dir "$dir")" ||
            die "'$1' isn't a folder sandbox-git can use: letters, digits, '.', '_', '-' and '/' only, no '..' (e.g. development/myapp or ~/development/myapp)."
    elif [ -n "$URL_PATH" ] && existing_dir="$(normalize_vm_dir "$(url_path_to_dir "$URL_PATH")")"; then
        dir="$existing_dir"
    else
        name="$(safe_name "$(basename "$REPO_TOP")")"
        # shellcheck disable=SC2088  # a literal ~, expanded in the VM
        dir="~/development/$name"
    fi
    # Your git identity, for sb-agent in the VM if it has none yet
    git_name="$(git config user.name || true)"; git_email="$(git config user.email || true)"
    setup_ssh

    info "Creating $dir in the VM as $VM_USER@$ADDR..."
    if ! vm_init_script "$dir" "$branch" "$git_name" "$git_email" | run_in_vm; then
        explain_failure "$WORK/ssh.out"
        die "Couldn't set up the repo in the VM."
    fi
    vm_dir="$(sed -n '/^DIR=/{s/^DIR=//p;q;}' "$WORK/ssh.stdout")"
    ok "The VM has a git repo at ${vm_dir:-$dir}."
    if grep -qx IDENTITY_SET "$WORK/ssh.stdout"; then
        ok "$VM_USER had no git identity in the VM, so it got yours: $git_name <$git_email>. To change it, in the VM as $VM_USER: git config --global user.name/user.email (init won't change it again)."
    fi

    url="ssh://$VM_USER@$(url_host "$ADDR")$(dir_to_url_path "$dir")"
    if git config --get "remote.$REMOTE.url" >/dev/null 2>&1; then
        git remote set-url "$REMOTE" "$url"
    else
        git remote add "$REMOTE" "$url"
    fi
    # git fetch --all, git remote update and git maintenance leave the VM alone, and no fetch from it
    # takes tags or makes sandbox/HEAD (git 2.48 and later would). A plain git fetch or pull from it
    # still works, but skips sandbox-git's scans and checks (docs/git-sync.md, "Plain git").
    git config "remote.$REMOTE.tagOpt" --no-tags
    git config "remote.$REMOTE.skipDefaultUpdate" true
    git config "remote.$REMOTE.skipFetchAll" true
    git config "remote.$REMOTE.followRemoteHEAD" never
    # A plain fetch that prunes would delete sandbox/BRANCH's reflog, where fetch looks for the
    # commits plain git brought in; this overrides a fetch.prune=true in your own git config. So
    # would git gc (auto gc too), which drops entries after 30 or 90 days: not for these refs.
    git config "remote.$REMOTE.prune" false
    git config "gc.refs/remotes/$REMOTE/*.reflogExpire" never
    git config "gc.refs/remotes/$REMOTE/*.reflogExpireUnreachable" never
    URL_HOST="$ADDR"; URL_PATH="$(dir_to_url_path "$dir")"
    ok "Remote '$REMOTE' is $url (origin and your other remotes are unchanged)."

    push_branch "$branch"
    write_aliases

    echo
    echo "Next:"
    note "In the VM, as $VM_USER:   cd $dir   and run the agent there; it commits on $branch."
    note "On this host, to get the agent's work back:   sandbox-git fetch${ALIAS_FETCH:+   (or: $ALIAS_FETCH)}"
    if grep -qx NO_IDENTITY "$WORK/ssh.stdout"; then
        echo
        warn "git has no user.name or user.email on this host, so $VM_USER in the VM didn't get your identity"
        warn "and has none: the agent can't commit without one. Set both on this host, then run init again:"
        note "  git config --global user.name 'Your Name'"
        note "  git config --global user.email 'you@example.com'"
    fi
}

cmd_push() {
    local branch="${1:-}"
    if [ -z "$branch" ]; then
        branch="$(current_branch)" || die "You're not on a branch (detached HEAD). Name one: sandbox-git push BRANCH"
    fi
    check_branch "$branch"
    load_remote
    [ -n "$URL_PATH" ] || die "This repo has no '$REMOTE' remote yet. Set it up first: sandbox-git --vm NAME init"
    resolve_address
    update_remote_address
    setup_ssh
    push_branch "$branch"
}

# Checks the VM's copy for work this host doesn't have; sets PROBLEMS (how many kinds were found)
check_vm_copy() {
    local n tag commit name what get others hex_re='^[0-9a-f]{40}([0-9a-f]{24})?$'
    PROBLEMS=0
    n="$(grep -c '^DIRTY ' "$WORK/ssh.stdout" || true)"
    if [ "$n" -gt 0 ]; then
        warn "The agent has $n uncommitted file(s) in the VM's checkout:"
        # Not head, which closes the pipe early: under pipefail, a long list would stop sandbox-git here
        sed -n 's/^DIRTY //p' "$WORK/ssh.stdout" | sed -n '1,10p' | indent
        PROBLEMS=$((PROBLEMS + 1))
    fi
    n="$(grep -c '^STASH ' "$WORK/ssh.stdout" || true)"
    if [ "$n" -gt 0 ]; then
        warn "The VM's copy has $n stash(es) (git stash list there)."
        PROBLEMS=$((PROBLEMS + 1))
    fi
    others="$(git remote | grep -vx "$REMOTE" | tr '\n' ' ' || true)"
    while read -r tag commit name; do
        case "$tag" in
            BRANCH) what="The VM's $name"; get="sandbox-git fetch $(shq "$name")" ;;
            DETACHED) what="The VM's detached HEAD"; get="in the VM, git switch -c NAME, then sandbox-git fetch NAME" ;;
            *) continue ;;
        esac
        # Merged means in one of your branches, or your other remotes' (not just fetched as sandbox/)
        if ! [[ $commit =~ $hex_re ]] || ! git cat-file -e "$commit^{commit}" 2>/dev/null; then
            warn "$what has commits this host hasn't fetched. Get them with: $get"
            PROBLEMS=$((PROBLEMS + 1))
        elif n="$(git rev-list --count "$commit" --not --branches --exclude="$REMOTE/*" --remotes)" &&
                [ "$n" -gt 0 ]; then
            warn "$what has $n commit(s) that aren't in your branches: review and merge them first ($get)."
            PROBLEMS=$((PROBLEMS + 1))
        elif [ -n "$others" ] &&
                n="$(git rev-list --count "$commit" --not --exclude="$REMOTE/*" --remotes)" &&
                [ "$n" -gt 0 ]; then
            note "$what is merged here, but $n of its commit(s) aren't pushed to ${others% } yet (they stay in your branches)."
        fi
    done <"$WORK/ssh.stdout"
}

# remove_own_refs: deletes sandbox-git's refs (every VM branch as fetched, scanned or not, and the
# scanned commits) and the remembered VM. Prints how many refs went.
remove_own_refs() {
    local n=0 ref
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        git update-ref -d "$ref" && n=$((n + 1))
    done <<<"$(git for-each-ref --format='%(refname)' refs/sandbox-git/)"
    git config --unset sandbox-git.vm 2>/dev/null || true
    git config --remove-section "gc.refs/remotes/$REMOTE/*" 2>/dev/null || true
    echo "$n"
}

cmd_remove() {
    local dir vm_copy=true n
    load_remote
    if [ -z "$URL_PATH" ]; then
        remove_aliases
        n="$(remove_own_refs)"
        ok "This repo has no '$REMOTE' remote, so there's no copy in a VM to remove."
        [ "$n" -eq 0 ] || note "Removed sandbox-git's $n ref(s) under refs/sandbox-git/ (the VM's branches as last fetched)."
        return 0
    fi
    dir="$(url_path_to_dir "$URL_PATH")"
    resolve_address
    setup_ssh

    info "Checking $dir in the VM ($VM_USER@$ADDR) for work this host doesn't have..."
    if ! vm_remove_script "$dir" check | run_in_vm; then
        explain_failure "$WORK/ssh.out"
        [ "$FORCE" = true ] ||
            die "Couldn't check the VM's copy, so nothing was removed. To remove only this host's side (remote '$REMOTE', its sandbox/ branches, the shell commands): sandbox-git remove --force"
        warn "The VM's $dir stays (it couldn't be reached); removing this host's side only."
        vm_copy=false
    elif grep -qx GONE "$WORK/ssh.stdout"; then
        note "There's no $dir in the VM (any more)."
        vm_copy=false
    elif grep -qx NOT_REPO "$WORK/ssh.stdout"; then
        warn "$dir in the VM isn't a git repo (or is a link, or sb-agent's home), so it's left as it is."
        vm_copy=false
    else
        check_vm_copy
        if [ "$PROBLEMS" -gt 0 ]; then
            [ "$FORCE" = true ] ||
                die "Nothing was removed. Get that work first, or to delete the VM's copy anyway: sandbox-git remove --force"
            warn "--force: deleting it anyway."
        else
            ok "Everything in the VM's copy is on this host."
        fi
    fi

    if [ "$vm_copy" = true ]; then
        if vm_remove_script "$dir" delete | run_in_vm && grep -qx REMOVED "$WORK/ssh.stdout"; then
            ok "Deleted $dir in the VM."
        else
            [ "$FORCE" = true ] || die "Couldn't delete $dir in the VM, so nothing here was removed either."
            warn "Couldn't delete $dir in the VM; removing this host's side anyway."
        fi
    fi

    git remote remove "$REMOTE"
    remove_own_refs >/dev/null
    ok "Removed remote '$REMOTE' and its sandbox/ branches (your own branches and other remotes are unchanged)."
    remove_aliases
}

# Sets FETCHED (the commit fetched as sandbox/$1), LOCAL_REF and LOCAL_NAME (what it's compared
# with: your branch of the same name, else the current branch) and BASE (their merge base, or the
# empty tree for unrelated histories).
compare_with_local() {
    local branch="$1" fetched
    # fetch passes the commit it just fetched; diff uses the last commit fetch scanned (SCANNED_REFS,
    # not sandbox/BRANCH, which a plain git fetch can move)
    FETCHED="${2:-}"
    [ -n "$FETCHED" ] || FETCHED="$(git rev-parse -q --verify "$SCANNED_REFS/$branch^{commit}")" || {
        fetched="$(git for-each-ref --format='%(refname)' "$SCANNED_REFS/" |
            sed "s|^$SCANNED_REFS/||" | clean)"
        if git rev-parse -q --verify "refs/remotes/$REMOTE/$branch^{commit}" >/dev/null; then
            die "sandbox-git fetch hasn't scanned sandbox/$branch here, so there's nothing scanned to show (a plain git fetch, or an IDE's, gets a branch without a scan). Scan it first: sandbox-git fetch $(shq "$branch")"
        elif [ -n "$fetched" ]; then
            say_error "There's no sandbox/$branch here. Branches fetch has scanned:"
            printf '%s\n' "$fetched" | indent >&2
            die "Name one (sandbox-git diff BRANCH), or get $branch from the VM: sandbox-git fetch $(shq "$branch")"
        elif git config --get "remote.$REMOTE.url" >/dev/null 2>&1; then
            die "There's no sandbox/$branch here: nothing has been fetched from the VM yet. Fetch it first: sandbox-git fetch $(shq "$branch")"
        else
            die "There's no sandbox/$branch here: this repo has no '$REMOTE' remote yet. Set it up first: sandbox-git --vm NAME init"
        fi
    }
    if git rev-parse -q --verify "refs/heads/$branch^{commit}" >/dev/null; then
        LOCAL_REF="refs/heads/$branch"; LOCAL_NAME="$branch"
    else
        git rev-parse -q --verify HEAD >/dev/null || die "This repo has no commits to compare with."
        LOCAL_REF=HEAD; LOCAL_NAME="$(current_branch || echo HEAD)"
        note "You have no branch '$branch'; comparing sandbox/$branch with $LOCAL_NAME."
    fi
    BASE="$(git merge-base "$LOCAL_REF" "$FETCHED" 2>/dev/null)" || BASE=""
    if [ -z "$BASE" ]; then
        warn "sandbox/$branch shares no history with $LOCAL_NAME; every file in it counts as new."
        BASE="$(git hash-object -t tree /dev/null)"
    fi
}

# The diff leaves out a file bigger than this, in bytes: its new version, or its old one if it was
# deleted. If only the old version is bigger, the new one shows in full instead of a diff. git can't
# diff a file over 1 GiB as text: it stops there, and every file after it would be missing.
DIFF_MAX_BYTES=50000000

# big_changes: for each file BASE..FETCHED changes that is too big to diff (see DIFF_MAX_BYTES),
# prints its kind, its path and a line saying how to see it, each ending in a NUL byte. The kind is
# skip (left out), full (left out, but its new version shows in full) or folder (left out, and a
# folder on the other side has its name). The line is shown through clean.py, and a line break in
# the name is written as \n or \r, so it can't start a line of its own.
big_changes() {
    python3 -I -c '
import shlex, subprocess, sys
base, fetched, limit = sys.argv[1], sys.argv[2], int(sys.argv[3])
raw = subprocess.run(["git", "diff-tree", "-r", "-z", "--no-renames", "--ignore-submodules=none", base, fetched],
                     stdout=subprocess.PIPE, check=True).stdout.split(b"\0")
# ":OLD_MODE NEW_MODE OLD_OBJECT NEW_OBJECT STATUS", then the path. A file has a mode that starts
# with 10. The mode is 000000 on a side with no file of that name (there may be a folder).
changes = [(raw[i][1:].split(), raw[i + 1]) for i in range(0, len(raw) - 1, 2)]
blobs = {meta[i + 2] for meta, _ in changes for i in (0, 1) if meta[i].startswith(b"10")}
sizes = subprocess.run(["git", "cat-file", "--batch-check=%(objectname) %(objectsize)"],
                       input=b"".join(blob + b"\n" for blob in blobs), stdout=subprocess.PIPE,
                       check=True).stdout
size = dict(line.split() for line in sizes.splitlines())

# big(META, SIDE): the size of the file on SIDE (0: BASE, 1: FETCHED) if over the limit, else 0
def big(meta, side):
    n = int(size[meta[side + 2]]) if meta[side].startswith(b"10") else 0
    return n if n > limit else 0

def name(path):
    return path.decode("utf-8", "replace").replace("\n", "\\n").replace("\r", "\\r")

# The new version decides. A big new version is left out. A big old version is left out too, but
# the new version then shows in full, unless the file was deleted.
found = []
for meta, path in changes:
    new, old = big(meta, 1), big(meta, 0)
    if new:
        found.append(["skip", path, "%s, %d MB" % (name(path), new // 1000000), fetched])
    elif old and meta[1] == b"000000":
        found.append(["skip", path, "%s, %d MB, deleted" % (name(path), old // 1000000), base])
    elif old:
        found.append(["full", path, "the old %s, %d MB (the new one is in full at the end)" % (
            name(path), old // 1000000), base])
# Every folder a changed path is in. The exclude pathspec for a big file would also hide the changes
# in a folder of that name on the other side, so show_diff shows those on their own.
folders = set()
if found:
    for _, path in changes:
        i = path.rfind(b"/")
        while i > 0 and path[:i] not in folders:
            folders.add(path[:i])
            i = path.rfind(b"/", 0, i)
for kind, path, what, commit in found:
    if path in folders:
        kind, what = "folder", what + " (the changes under %s/ are at the end)" % name(path)
    line = "Not shown: %s. To see it: git show %s" % (what, shlex.quote(commit + ":" + name(path)))
    sys.stdout.buffer.write(b"\0".join([kind.encode(), path, line.encode("utf-8"), b""]))
' "$BASE" "$FETCHED" "$DIFF_MAX_BYTES"
}

# text_diff ARGS: git diff, every file as text, with no external diff tool or textconv filter, and
# every submodule change, whatever .gitmodules or your settings say to ignore
text_diff() {
    git --no-pager -c core.quotePath=true diff --text --no-color --no-ext-diff --no-textconv --ignore-submodules=none "$@"
}

# diff_text: prints what show_diff pages. First big_changes' lines, then the diff without those
# files. Then the changes under each folder named like one of them (a pathspec for a path matches
# everything under a folder of that name too), and the new version of each file that was big
# before, in full. Fails if git did.
diff_text() {
    local kind path line excluded kept under full status=0
    excluded=(); kept=(); under=(); full=()
    while IFS= read -r -d '' kind && IFS= read -r -d '' path && IFS= read -r -d '' line; do
        printf '%s\n' "$line"
        excluded+=(":(top,exclude,literal)$path")
        case "$kind" in
          folder) under+=(":(top,literal)$path/") ;;
          *) kept+=(":(top,exclude,literal)$path") ;;
        esac
        [ "$kind" != full ] || full+=(":(top,literal)$path")
    done <"$WORK/diff-big"
    if [ -s "$WORK/diff-big" ]; then echo; fi
    text_diff "$BASE" "$FETCHED" -- :/ ${excluded[@]+"${excluded[@]}"} || status=$?
    if [ "${#under[@]}" -gt 0 ]; then
        printf '\nThe changes under the folders named at the top:\n'
        text_diff "$BASE" "$FETCHED" -- "${under[@]}" ${kept[@]+"${kept[@]}"} || status=$?
    fi
    if [ "${#full[@]}" -gt 0 ]; then
        printf '\nThe new versions named at the top, in full (git shows each as a new file):\n'
        text_diff "$(git hash-object -t tree /dev/null)" "$FETCHED" -- "${full[@]}" || status=$?
    fi
    return "$status"
}

# Shows the full diff BASE..FETCHED, cleaned, in a pager. --text shows every file's contents: one NUL
# byte makes git call a file binary, so without it a script that still runs would show only as
# "Binary files ... differ", and so would a file .gitattributes marks -diff or binary. A real binary
# file shows as its bytes, made safe by clean.py. A file too big to diff gets a line instead (see
# DIFF_MAX_BYTES). Fails, saying so, if the diff stopped before the end.
show_diff() {
    local mode="" piped
    [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && mode=diff-color
    big_changes >"$WORK/diff-big" ||
        warn "Couldn't list the files too big to show (see the error above). The diff may stop at one."
    piped=(0 0 0)
    diff_text | clean ${mode:+"$mode"} | page || piped=("${PIPESTATUS[@]}")
    # Quitting the pager early is fine: clean reads all of git's output before it writes, so git
    # still ends normally. git could only get SIGPIPE (141) if clean failed, and clean's status
    # shows that.
    if { [ "${piped[0]}" -ne 0 ] && [ "${piped[0]}" -ne 141 ]; } || [ "${piped[1]}" -ne 0 ]; then
        say_error "The diff is incomplete: it stopped early (git exit status ${piped[0]}, clean.py ${piped[1]}; see the error above). Files after the last one shown are missing. Read them with: git show $FETCHED:PATH"
        return 1
    fi
}

cmd_diff() {
    local branch="${1:-}" moved
    if [ -z "$branch" ]; then
        branch="$(current_branch)" || die "You're not on a branch (detached HEAD). Name one: sandbox-git diff BRANCH"
    fi
    check_branch "$branch"
    compare_with_local "$branch"
    info "sandbox/$branch as fetch scanned it: commit $FETCHED, against $LOCAL_NAME."
    moved="$(git rev-parse -q --verify "refs/remotes/$REMOTE/$branch^{commit}")" || moved=""
    if [ -n "$moved" ] && ! same_files "$moved" "$FETCHED"; then
        if git merge-base --is-ancestor "$moved" "$LOCAL_REF" && ! git merge-base --is-ancestor "$moved" "$FETCHED"; then
            warn "sandbox/$branch has moved since fetch scanned it, to $moved, which fetch didn't scan, and that commit is in $LOCAL_NAME already: plain git merged it (a git pull, or an IDE's sync), or it's your own, which you pushed. This diff shows the scanned commit. To scan it: sandbox-git fetch $(shq "$branch")"
        else
            warn "sandbox/$branch has moved since fetch scanned it, to $moved, which fetch didn't scan (a plain git fetch or pull, or an IDE's sync, does that). This diff shows the scanned commit. To scan the new one: sandbox-git fetch $(shq "$branch")"
        fi
    fi
    show_diff
}
