# shellcheck shell=bash
# The fetch command: fetching the agent's commits, copying them out, scanning them.
# Part of sandbox-git, which sources it.

# The most files, and bytes in them, that fetch lists and copies out. A git bomb (tree-size.py) is
# refused before anything lists its files. Real repos are far smaller: Chromium has about 400,000.
MAX_FILES="${SANDBOX_GIT_MAX_FILES:-1000000}"
MAX_BYTES="${SANDBOX_GIT_MAX_BYTES:-10000000000}"

# check_size BRANCH: refuses FETCHED if it has more files or bytes than MAX_FILES or MAX_BYTES
check_size() {
    local counted rc=0
    case "$MAX_FILES$MAX_BYTES" in
      *[!0-9]*) die "SANDBOX_GIT_MAX_FILES and SANDBOX_GIT_MAX_BYTES must be whole numbers." ;;
    esac
    counted="$(python3 -I "$SANDBOX_GIT_LIB/tree-size.py" "$FETCHED" "$MAX_FILES" "$MAX_BYTES")" || rc=$?
    case "$rc" in
      0) ;;
      1) die "sandbox/$1 is too big to scan: more than $MAX_FILES files or $MAX_BYTES bytes (counted ${counted% *} files, ${counted#* } bytes, then stopped). That's a git bomb or files committed by mistake. Nothing was scanned and sandbox/$1 didn't move: don't merge it. To scan it anyway, set SANDBOX_GIT_MAX_FILES or SANDBOX_GIT_MAX_BYTES higher." ;;
      *) die "Couldn't count sandbox/$1's files (see the error above). Nothing was scanned." ;;
    esac
}

# point_sandbox_ref BRANCH: points sandbox/BRANCH at FETCHED, once fetch has scanned it (or found it
# already merged). The same commit goes in SCANNED_REFS, for diff: plain git never writes there,
# but a plain git fetch can move sandbox/BRANCH. Both move, or neither does. sandbox/BRANCH moves
# only from where it was before the scan (SANDBOX_BEFORE), and only if its reflog has nothing new
# since plain_git_walk read it (WALK_TOP): if plain git moved it while the scanners ran, even
# away and back again, it stays where that put it, so the next fetch sees the move.
point_sandbox_ref() {
    local tracking="refs/remotes/$REMOTE/$1" before="${SANDBOX_BEFORE:-${FETCHED//?/0}}" top
    top="$(git reflog show -n 1 --date=unix --format='%H %gd %gs' "$tracking" -- 2>/dev/null)" || top=""
    if [ "$top" != "${WALK_TOP:-}" ]; then
        moved_during_scan "$1"
        return 0
    fi
    if printf 'update %s %s\nupdate %s %s %s\n' "$SCANNED_REFS/$1" "$FETCHED" "$tracking" "$FETCHED" "$before" |
            git update-ref -m "sandbox-git fetch" --stdin 2>"$WORK/update-ref.err"; then
        # Plain git had put sandbox/BRANCH there already: an update that changes nothing writes no
        # reflog entry, so note the newest one, as the walk read it, where the next fetch's walk stops
        [ "$before" != "$FETCHED" ] || note_walked "$1" "$top"
        return 0
    fi
    if [ "$(git rev-parse -q --verify "$tracking" || echo "${FETCHED//?/0}")" != "$before" ]; then
        moved_during_scan "$1"
        return 0
    fi
    clean <"$WORK/update-ref.err" >&2 || true
    die "Couldn't point sandbox/$1 at the fetched commit (git's reason is above)."
}

# moved_during_scan BRANCH: plain git moved sandbox/BRANCH while fetch scanned. Records the scan,
# leaves sandbox/BRANCH where plain git put it, and says so.
moved_during_scan() {
    git update-ref -m "sandbox-git fetch" "$SCANNED_REFS/$1" "$FETCHED" ||
        die "Couldn't record the scan of sandbox/$1."
    ATTENTION=true
    warn "sandbox/$1 moved while fetch scanned (a plain git fetch, or an IDE's sync), so it stays where that put it. Run sandbox-git fetch again to scan the new commit."
}

# note_walked BRANCH ENTRY: keeps ENTRY, the newest reflog entry of sandbox/BRANCH (hash, time and
# message) as plain_git_walk read it, in WALKED_REFS/BRANCH, as a blob, for the next walk to
# stop at. Without a reflog (no ENTRY), nothing.
note_walked() {
    local entry="$2" blob
    [ -n "$entry" ] || return 0
    if ! blob="$(printf '%s\n' "$entry" | git hash-object -w --stdin)" ||
            ! git update-ref -m "sandbox-git fetch" "$WALKED_REFS/$1" "$blob"; then
        warn "Couldn't note how far fetch read sandbox/$1's reflog, so the next fetch may warn again about commits it reported now."
    fi
}

# plain_git_walk NAME [BRANCH]: adds to PLAIN_GOT, as "COMMIT NAME" lines, newest first, each commit
# something other than sandbox-git (a plain git fetch or pull, or an IDE's sync) pointed sandbox/NAME
# at since sandbox-git last did, but the scan on record for NAME. They come from the ref's reflog, as
# one move can hide another (the VM drops a commit a pull merged, and a later fetch moves past it);
# without a reflog (core.logAllRefUpdates off), only where it points now. The walk stops at
# sandbox-git's own last entry, or at the one note_walked kept while its commit is the scan on
# record, whichever comes first. When NAME is BRANCH, the branch being fetched, sets WALK_TOP: the
# reflog's newest entry, as read here.
plain_git_walk() {
    local ref="refs/remotes/$REMOTE/$1" line hash rest seen=" " walked reflog scanned
    scanned="$(git rev-parse -q --verify "$SCANNED_REFS/$1^{commit}")" || scanned=""
    walked="$(git cat-file blob "$WALKED_REFS/$1" 2>/dev/null)" || walked=""
    reflog="$(git reflog show --date=unix --format='%H %gd %gs' "$ref" -- 2>/dev/null)" || reflog=""
    # The newest entry, which point_sandbox_ref compares with the one after the scan
    [ "$1" != "${2:-}" ] || WALK_TOP="${reflog%%$'\n'*}"
    while IFS= read -r line; do
        hash="${line%% *}" rest="${line#* }"
        [ -n "$hash" ] || continue
        [ "${rest#* }" != "sandbox-git fetch" ] || break
        # Only while that entry's commit is still the scan on record (not after the record went)
        [ -z "$walked" ] || [ "$line" != "$walked" ] || [ "$hash" != "$scanned" ] || break
        case "$seen" in *" $hash "*) continue ;; esac
        seen="$seen$hash "
        [ "$hash" != "$scanned" ] || continue
        git cat-file -e "$hash^{commit}" 2>/dev/null || continue
        PLAIN_GOT="$PLAIN_GOT$hash $1"$'\n'
    done <<<"$([ -z "$reflog" ] || printf '%s\n' "$reflog"
        git rev-parse -q --verify "$ref^{commit}" 2>/dev/null)"
}

# collect_plain_git BRANCH: walks every sandbox/ ref into PLAIN_GOT (plain_git_walk), and keeps in
# TREES_SCANNED, as "NAME TREE" lines, the files (the tree) of the commit fetch last scanned for each
# branch, before the prune takes away those of the branches the VM no longer has.
collect_plain_git() {
    local ref
    PLAIN_GOT=""; WALK_TOP=""
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        # sandbox/HEAD, which a plain git fetch makes, names a branch: it isn't one
        git symbolic-ref -q "$ref" >/dev/null && continue
        plain_git_walk "${ref#"refs/remotes/$REMOTE/"}" "$1"
    done <<<"$(git for-each-ref --format='%(refname)' "refs/remotes/$REMOTE/")"
    TREES_SCANNED="$(git for-each-ref --format='%(refname) %(tree)' "$SCANNED_REFS/" | sed "s|^$SCANNED_REFS/||")"
}

# prune_gone: removes sandbox/X of each branch the VM no longer has, as --prune would, with its
# scanned commit and walked note, and sandbox/HEAD, which a plain git fetch makes. That takes the
# reflog of sandbox/X, the only record of what plain git got there, so it runs only once
# report_plain_git has warned about that: if fetch stops before, the next fetch warns again.
prune_gone() {
    local ref name
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        # Only the prefix this ref has: the VM names its branches, and refs/sandbox-git/walked/x is one
        case "$ref" in
          "refs/remotes/$REMOTE/"*) name="${ref#"refs/remotes/$REMOTE/"}" ;;
          "$SCANNED_REFS/"*) name="${ref#"$SCANNED_REFS/"}" ;;
          *) name="${ref#"$WALKED_REFS/"}" ;;
        esac
        if ! git symbolic-ref -q "$ref" >/dev/null; then
            git rev-parse -q --verify "$VM_REFS/$name" >/dev/null && continue
        fi
        git update-ref --no-deref -d "$ref" || true
    done <<<"$(git for-each-ref --format='%(refname)' "refs/remotes/$REMOTE/" "$SCANNED_REFS/" "$WALKED_REFS/")"
}

# unscanned_plain_git SCANNED REV...: the lines of PLAIN_GOT ("COMMIT NAME", each commit once) whose
# commit is in the history of a REV and has files no scan read as they are: its tree is neither that
# of fetch's last scan of NAME (TREES_SCANNED) nor that of SCANNED (if not empty), the commit this
# fetch scanned. Another branch's scan doesn't count: you may have left that one unmerged for what
# it found. Only the whole tree is compared, never the files in it, so a git bomb costs nothing
# here. Fails if git can't read the commits.
unscanned_plain_git() {
    local skip="" commit name tree scanned
    [ -n "$PLAIN_GOT" ] || return 0
    if [ -n "$1" ]; then skip="$(git rev-parse -q --verify "$1^{tree}")" || return 1; fi
    shift
    printf '%s' "$PLAIN_GOT" | awk '!seen[$1]++' >"$WORK/plain-got" || return 1
    awk '{ print $1 "^{tree}" }' "$WORK/plain-got" |
        git cat-file --batch-check='%(objectname)' >"$WORK/plain-trees" || return 1
    while IFS=' ' read -r commit name && IFS= read -r tree <&3; do
        [ "$tree" != "$skip" ] || continue
        scanned="$(awk -v n="$name" '$1 == n { print $2 }' <<<"$TREES_SCANNED")"
        [ "$tree" != "$scanned" ] || continue
        printf '%s %s\n' "$commit" "$name"
    done <"$WORK/plain-got" 3<"$WORK/plain-trees" >"$WORK/plain-unscanned" || return 1
    [ -s "$WORK/plain-unscanned" ] || return 0
    git rev-list "$@" -- >"$WORK/history" || return 1
    # One pass over the history, which can be long
    awk 'NR == FNR { want[$1] = $0; next } $1 in want { print want[$1]; delete want[$1] }' \
        "$WORK/plain-unscanned" "$WORK/history" || return 1
}

# report_plain_git [SCANNED]: warns about each commit plain git got from the VM (PLAIN_GOT) that is in
# one of your branches, or a detached HEAD, and that no scan covers (unscanned_plain_git). SCANNED is
# the commit this fetch scanned, if it scanned one.
report_plain_git() {
    local revs=(--branches) found commit name where shown=10 lines gone=""
    [ -n "$PLAIN_GOT" ] || return 0
    if git rev-parse -q --verify HEAD >/dev/null; then revs+=(HEAD); fi
    if ! found="$(unscanned_plain_git "${1:-}" "${revs[@]}")"; then
        ATTENTION=true
        warn "Couldn't check whether your branches hold commits plain git got from the VM (see the error above). If you pulled from the VM with plain git (or an IDE's sync), scan those branches with vulnerability-scanning.sh (or scanRepo) before you push them."
        return 0
    fi
    [ -n "$found" ] || return 0
    ATTENTION=true
    while IFS=' ' read -r commit name; do
        where="$(git for-each-ref --count=5 --contains "$commit" --format='%(refname:short)' refs/heads/ | tr '\n' ' ')"
        where="${where% }"
        printf '%s from sandbox/%s, in %s\n' "$commit" "$name" "${where:-HEAD (no branch)}"
    done <<<"$found" | clean >"$WORK/plain-git.txt"
    # The branches the VM no longer has: prune_gone takes their reflogs once this has warned
    while IFS=' ' read -r commit name; do
        git rev-parse -q --verify "$VM_REFS/$name" >/dev/null && continue
        case "$gone " in *" $name "*) ;; *) gone="$gone $name" ;; esac
    done <<<"$found"
    warn "Plain git (a git pull, or an IDE's sync) brought these commits from the VM into your branches (or they're your own, which you pushed), and fetch never scanned a commit with their files on that branch:"
    lines="$(wc -l <"$WORK/plain-git.txt" | tr -d ' ')"
    head -n "$shown" "$WORK/plain-git.txt" | indent
    if [ "$lines" -le "$shown" ]; then
        rm -f "$WORK/plain-git.txt"
    else
        echo "... and $((lines - shown)) more, in $WORK/plain-git.txt" | indent
    fi
    note "Before you push those branches, scan each one with vulnerability-scanning.sh (or scanRepo) while it's checked out. fetch warns about each commit until it has fetched that branch from the VM again (sandbox-git fetch BRANCH)."
    if [ -n "$gone" ]; then
        note "The VM no longer has the branch(es)$(printf '%s' "$gone" | clean), so this is the only warning about the commits from there."
    fi
}

# show_stat FROM FILE: the files that differ between FROM and FETCHED, then a line that adds them
# up. All are saved in FILE; FILES_SHOWN are shown.
show_stat() {
    local files
    git --no-pager -c core.quotePath=true diff --no-color --no-ext-diff --no-textconv \
        --ignore-submodules=none --stat=100 "$1" "$FETCHED" -- | clean >"$2"
    # A line for each file, then one that adds them up
    files=$(($(wc -l <"$2") - 1))
    if [ "$files" -lt 1 ]; then
        echo "none" | indent
    elif [ "$files" -le "$FILES_SHOWN" ]; then
        indent <"$2"
    else
        {
            head -n "$FILES_SHOWN" "$2"
            echo " ... and $((files - FILES_SHOWN)) more, in ${2##*/}"
            tail -n 1 "$2"
        } | indent
    fi
}

# fetch_show_changes BRANCH: what the agent did: its commits, and the files they changed. The lists
# are saved in full in the report folder: commits.txt, changed-files.txt and, when plain git
# merged some of the VM's commits (SINCE_SCAN), changed-since-scan.txt, against SCAN_BASE.
fetch_show_changes() {
    local branch="$1" new behind c not=("$LOCAL_REF") lacks="that $LOCAL_NAME doesn't"
    if [ "$SINCE_SCAN" = true ] && [ -n "$LAST_SCANNED" ]; then
        # All but the commits both your branch and the last scan have
        not=()
        while IFS= read -r c; do
            [ -z "$c" ] || not+=("$c")
        done <<<"$(git merge-base --all "$LOCAL_REF" "$LAST_SCANNED" || true)"
        lacks="that $LOCAL_NAME or fetch's last scan doesn't have"
    fi
    new="$(git rev-list --count "$FETCHED" --not ${not[@]+"${not[@]}"} --)"
    behind="$(git rev-list --count "$FETCHED..$LOCAL_REF")"
    echo
    git --no-pager -c log.showSignature=false log --no-color --date=short \
        --format='%h %ad %an: %s' "$FETCHED" --not ${not[@]+"${not[@]}"} -- | clean >"$WORK/commits.txt"
    if [ "$new" -eq 0 ]; then
        info "sandbox/$branch ($(git rev-parse --short "$FETCHED")) has no commits $lacks, but fetch has no scan of its files, so it scans them now."
    else
        info "sandbox/$branch ($(git rev-parse --short "$FETCHED")) has $new commit(s) $lacks:"
        show_list "$WORK/commits.txt" "$LOG_SHOWN" | indent
    fi
    if [ "$behind" -gt 0 ] && [ "$LOCAL_NAME" != HEAD ]; then
        note "$LOCAL_NAME also has $behind commit(s) the VM doesn't. After merging, send them with: sandbox-git push $(shq "$LOCAL_NAME")"
    fi
    echo
    info "Files changed on sandbox/$branch since it left $LOCAL_NAME:"
    show_stat "$BASE" "$WORK/changed-files.txt"
    if [ "$SINCE_SCAN" = false ]; then
        :
    elif [ -n "$LAST_SCANNED" ]; then
        echo
        info "Files on sandbox/$branch that differ from fetch's last scan (plain git may have merged them into $LOCAL_NAME):"
        show_stat "$SCAN_BASE" "$WORK/changed-since-scan.txt"
    else
        echo
        info "Files on sandbox/$branch, all of them, as fetch has no record of a scan (plain git may have merged them into $LOCAL_NAME):"
        show_stat "$SCAN_BASE" "$WORK/changed-since-scan.txt"
    fi
}

# fetch_copy_out BRANCH: copies the fetched files out (raw blobs, no checkout) for the scanners,
# and flags risky changes.
fetch_copy_out() {
    local branch="$1" stats rc=0 copied left_out collisions
    # After a plain git pull, also every file that differs from the last scan (SCAN_BASE: with no
    # record of one, every file). That diff comes first, so what merging brings in sets a file's
    # status: export.py keeps the last one for each path.
    {
        if [ "$SINCE_SCAN" = true ]; then
            git diff-tree -r -z --no-renames --ignore-submodules=none --name-status "$SCAN_BASE" "$FETCHED"
        fi
        git diff-tree -r -z --no-renames --ignore-submodules=none --name-status "$BASE" "$FETCHED"
    } >"$WORK/changes"
    mkdir -p "$WORK/files/tree" "$WORK/left-out"
    echo
    info "Copying sandbox/$branch's files into $WORK/files/tree (raw contents: nothing checked out, nothing run)..."
    # Under the file size limit: export.py flags a file past it as not scanned
    stats="$(limit_file_size
        python3 -I "$SANDBOX_GIT_LIB/export.py" "$WORK/files" "$WORK/left-out" "$FETCHED" "$WORK/changes" \
        "$WORK/review.txt" "$WORK/shell-scripts" "$WORK/unchanged")" || rc=$?
    case "$rc" in
      0|2|3) ;;
      *) die "Couldn't copy the fetched files out for scanning (see the error above). Nothing was scanned; don't merge until it works." ;;
    esac
    copied="${stats%% *}"; stats="${stats#* }"; left_out="${stats%% *}"; collisions="${stats#* }"
    note "Copied $copied files, none executable. Kept $left_out ignore/scanner-settings file(s) apart in $WORK/left-out, so the VM's settings can't hide anything from the scanners; gitleaks' second scan still reads them."
    [ "$collisions" -eq 0 ] || note "$collisions file(s) clash with another's name on this file system; they're in $WORK/files/collision-*/ or $WORK/left-out/collision-*/."
    if [ "$rc" -eq 0 ]; then
        ok "No risky changes flagged."
    else
        warn "Changes that deserve a close look before you merge:"
        show_list "$WORK/review.txt" 25
        [ "$rc" -ne 3 ] || ATTENTION=true
    fi
}

# fetch_next_steps BRANCH: how to read, merge and send back what was fetched.
fetch_next_steps() {
    local branch="$1" b l answer offered merged=false
    echo
    echo "Next:"
    b="$(shq "$branch")"; l="$(shq "$LOCAL_NAME")"
    # On no branch (a detached HEAD), the hints name the VM's branch, which the merge hint makes
    [ "$LOCAL_NAME" != HEAD ] || l="$b"
    git merge-base --is-ancestor "$FETCHED" "$LOCAL_REF" && merged=true
    [ "$merged" = true ] || note "Read every change:              sandbox-git diff $b"
    # Plain git merged some of it already, and sandbox-git diff compares with your branch, so it
    # leaves that out. The diff since the last scan is saved too, made safe to show like the other
    # reports, under the same file size limit as everything written from what the VM sent.
    if [ "$SINCE_SCAN" = false ] || [ -z "$LAST_SCANNED" ]; then
        :
    elif (BASE="$LAST_SCANNED"; limit_file_size; { big_changes >"$WORK/diff-big" && diff_text | clean; } >"$WORK/diff.txt"); then
        note "Read what changed since the last scan: $WORK/diff.txt (sandbox-git diff leaves out what plain git merged)"
    else
        ATTENTION=true
        warn "Couldn't save the diff since the last scan (see the error above). Read it with: git diff --no-ext-diff --no-textconv --ignore-submodules=none $LAST_SCANNED $FETCHED"
    fi
    # The scanned commit, not sandbox/BRANCH: anything that moves that ref later (a plain git
    # fetch, an IDE's auto-fetch) would make the same commands show or merge commits nobody scanned.
    note "Look at one file:               git show $FETCHED:path/to/file"
    echo
    if [ "$merged" = true ] && [ "$SINCE_SCAN" = true ]; then
        warn "This commit is in $LOCAL_NAME already: plain git merged it, or commits before it, before this scan (or it's your own, which you pushed). If the report found something, fix it in $LOCAL_NAME before you push."
    elif [ "$merged" = true ]; then
        note "$LOCAL_NAME has this commit already, so there's nothing to merge. If the report found something, fix it in $LOCAL_NAME before you push."
    elif [ "$LOCAL_NAME" = HEAD ]; then
        # On no branch (a detached HEAD), and with no branch of that name: make one at the commit
        important "Once you're satisfied, make a branch at the commit scanned above (you're on no branch):"
        printf '        %b%s%b\n' "$GRN$BLD" "git switch -c $b $FETCHED" "$RST"
        note "  (or merge it into a branch of yours: git switch BRANCH && git merge $FETCHED)"
    else
        important "Merge once you're satisfied, with the commit scanned above:"
        printf '        %b%s%b\n' "$GRN$BLD" "git switch $l && git merge --ff-only $FETCHED" "$RST"
        note "  (if $LOCAL_NAME has new commits too: git merge $FETCHED)"
    fi
    echo
    if [ "$LOCAL_NAME" = HEAD ] && [ "$merged" = true ]; then
        note "You're on no branch: to push, switch to a branch first (git switch BRANCH), then push it and send it back with sandbox-git push BRANCH."
    else
        note "Then push as usual (git push origin $l) and send the result back: sandbox-git push $l"
    fi
    note "Merged code is the agent's code: build, test and run it in the VM, not on this host."

    if [ -t 0 ] && [ -t 1 ] && offered="$(diff_offered)"; then
        answer=""
        echo
        if [ "$offered" = since ]; then
            printf 'Show the diff since the last scan now? [Y/n] '
        else
            printf 'Show the full diff now? [Y/n] '
        fi
        read -r answer || answer=n
        case "$answer" in
          [nN]*) ;;
          *) if [ "$offered" = since ]; then
                 BASE="$LAST_SCANNED" show_diff || ATTENTION=true
             else
                 show_diff || ATTENTION=true
             fi ;;
        esac
    fi
}

# diff_offered: what fetch_next_steps offers to show: "since" after a plain git pull, the diff
# since the last scan, which holds what plain git merged; else "full", the diff from your branch,
# unless your branch has the commit already, when that would be empty. Fails if there's nothing to
# offer.
diff_offered() {
    if [ "$SINCE_SCAN" = true ] && [ -n "$LAST_SCANNED" ]; then
        echo since
    elif ! git merge-base --is-ancestor "$FETCHED" "$LOCAL_REF" 2>/dev/null; then
        echo full
    else
        return 1
    fi
}

cmd_fetch() {
    local branch="${1:-}" vm_branches commit name held LAST_SCANNED SINCE_SCAN SCAN_BASE SANDBOX_BEFORE
    local PLAIN_GOT TREES_SCANNED
    if [ -z "$branch" ]; then
        branch="$(current_branch)" || die "You're not on a branch (detached HEAD). Name the VM's branch: sandbox-git fetch BRANCH"
    fi
    check_branch "$branch"
    load_remote
    [ -n "$URL_PATH" ] || die "This repo has no '$REMOTE' remote yet. Set it up first: sandbox-git --vm NAME init"
    resolve_address
    update_remote_address
    setup_ssh

    # Every branch in the VM, into $VM_REFS/ only (never your own branches or tags). sandbox/BRANCH
    # moves only at the end, once this run has copied and scanned BRANCH: an interrupted or failed
    # fetch, or fetching another branch, never leaves it on commits nobody scanned. --refmap= stops
    # git from also updating sandbox/* through the remote's own fetch setting.
    info "Fetching from the VM ($VM_USER@$ADDR, $(url_path_to_dir "$URL_PATH"))..."
    if ! git_vm fetch --no-tags --no-recurse-submodules --prune --refmap= "$REMOTE" "+refs/heads/*:$VM_REFS/*"; then
        explain_failure "$WORK/git.out" "$branch"
        die "Couldn't fetch from the VM."
    fi
    vm_branches="$(git for-each-ref --format='%(refname)' "$VM_REFS/" |
        sed "s|^$VM_REFS/||" | tr '\n' ' ' | clean)"
    ok "Fetched. Branches in the VM: ${vm_branches:-none}"
    # What plain git got, on every sandbox/ ref. Those of branches the VM no longer has go only once
    # report_plain_git has warned about them (prune_gone).
    collect_plain_git "$branch"
    if ! commit="$(git rev-parse -q --verify "$VM_REFS/$branch^{commit}")"; then
        report_plain_git
        prune_gone
        if [ -z "$vm_branches" ]; then
            say_error "The VM's repo has no branches yet (nothing was pushed or committed there). Send yours with: sandbox-git push"
        else
            say_error "The VM has no branch '$branch'. Fetch one of the branches above: sandbox-git fetch BRANCH"
        fi
        # Your branches may hold commits plain git got, which no scan covers: that's status 2
        if [ "$ATTENTION" = true ]; then exit 2; fi
        exit 1
    fi

    compare_with_local "$branch" "$commit"
    SANDBOX_BEFORE="$(git rev-parse -q --verify "refs/remotes/$REMOTE/$branch")" || SANDBOX_BEFORE=""
    LAST_SCANNED="$(git rev-parse -q --verify "$SCANNED_REFS/$branch^{commit}")" || LAST_SCANNED=""
    # After a plain git pull, your branch may hold the VM's commits unscanned. If the VM's commit
    # holds them too, the review also covers every file that differs from fetch's last scan
    # (SCAN_BASE), not only what your branch doesn't have; with no record of a scan, every file.
    # One the VM's commit doesn't hold, this scan can't review: report_plain_git warns about it.
    SINCE_SCAN=false
    if ! held="$(unscanned_plain_git "" "$LOCAL_REF")"; then
        SINCE_SCAN=true
    else
        while IFS=' ' read -r commit name; do
            [ -n "$commit" ] || continue
            if git merge-base --is-ancestor "$commit" "$FETCHED"; then SINCE_SCAN=true; break; fi
        done <<<"$held"
    fi
    SCAN_BASE=""
    [ "$SINCE_SCAN" = false ] || SCAN_BASE="${LAST_SCANNED:-$(git hash-object -t tree /dev/null)}"
    # No scan only if your branch has the commit and fetch's last scan of this branch read the same
    # files: so the scanned commit diff shows (SCANNED_REFS) always has files a scan read. Another
    # branch's scan doesn't count: you may have left it unmerged for what it found.
    if git merge-base --is-ancestor "$FETCHED" "$LOCAL_REF" 2>/dev/null && same_files "$FETCHED" "$LAST_SCANNED"; then
        point_sandbox_ref "$branch"
        ok "Nothing new: everything on sandbox/$branch is already in $LOCAL_NAME."
        report_plain_git
        prune_gone
        return 0
    fi

    check_size "$branch"
    if [ "$SINCE_SCAN" = false ]; then
        :
    elif [ -n "$LAST_SCANNED" ]; then
        note "Plain git (a git pull, or an IDE's sync) brought commits from the VM into $LOCAL_NAME before any scan (or they're your own, which you pushed). So this scan also reviews every file that differs from fetch's last scan, $LAST_SCANNED."
    else
        note "Plain git (a git pull, or an IDE's sync) brought commits from the VM into $LOCAL_NAME (or they're your own, which you pushed), and fetch has no record of scanning sandbox/$branch. So it scans sandbox/$branch even where $LOCAL_NAME has it, and reviews every file in it as new, yours included."
    fi
    fetch_show_changes "$branch"

    fetch_copy_out "$branch"

    echo
    run_scanners "$WORK/files" "$WORK/left-out" "$branch"
    point_sandbox_ref "$branch"
    report_plain_git "$FETCHED"
    prune_gone
    if [ "$KEEP" = true ]; then
        note "The copied files stay in $WORK/files, and the ignore/scanner-settings files in $WORK/left-out (delete the folder when you're done)."
    fi
    note "Reports: $WORK"

    fetch_next_steps "$branch"
}
