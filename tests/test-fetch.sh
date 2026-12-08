#!/bin/bash
# Runs sandbox-git's whole workflow, from init to remove, on one planted problem per scanner (the
# files in docs/vulnerability-test.md, their only copy). Each level proves more:
#
#   tests/test-fetch.sh                 a fake VM and stand-in scanners: sandbox-git's logic, including
#                                       what a hostile VM can try. tests/check.sh runs this.
#   tests/test-fetch.sh --real          a fake VM and your scanners: run it after installing them
#   tests/test-fetch.sh --vm NAME       your VM and your scanners: run it after creating a VM
#   tests/test-fetch.sh --host ADDRESS  the same, for a VM sandbox-git can't look up by name
#
# The fake VM is a temp folder: a stand-in ssh runs each command there, with HOME set to that folder.
# The real ssh isn't used for it, as it would log in to your real home, where remove deletes folders.
# With the stand-in scanners, the test also logs each call to ssh, git and less, and checks each for
# the settings in tests/vm-flags.sh.
# With --vm or --host, the test makes a throwaway repo in the VM's ~/development and removes it. --real,
# --vm and --host need the network: semgrep downloads its rules and osv-scanner looks versions up.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/stub-scanners.sh
. "$REPO_DIR/tests/stub-scanners.sh"
# shellcheck source=tests/vm-flags.sh
. "$REPO_DIR/tests/vm-flags.sh"
DOC="$REPO_DIR/docs/vulnerability-test.md"
BRANCH=test-branch
KEY="AKIA""FAKEKEY2TESTONLY"    # the key config.js plants, in two parts so gitleaks passes this file
AGENT=(-c user.name=agent -c user.email=agent@example.invalid -c commit.gpgsign=false)

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}" >&2
    exit 2
}

MODE=stubs
TARGET=(--host 192.0.2.1)   # the stand-in ssh ignores it
case "${1:-}" in
  "") ;;
  --real) MODE=real ;;
  --vm|--host) [ $# -eq 2 ] || usage; MODE=vm; TARGET=("$1" "$2") ;;
  *) usage ;;
esac

export TMPDIR="$T/tmp"          # for fetch's reports
mkdir "$T/tmp" "$T/bin" "$T/config"
VM_COPY=false
HOST_REPO=""

# Progress only when someone is checking their own setup
passed() { [ "$MODE" = stubs ] || echo "ok: $1"; }

# sandbox_git ARGS...: runs it in the test repo, with its output in $T/out and its status in RC
sandbox_git() {
    RC=0
    (cd "$HOST_REPO" && PATH="$TEST_PATH" "$REPO_DIR/sandbox-git" "$@") >"$T/out" 2>&1 </dev/null || RC=$?
}

# expect WHAT WANT TEXT...: the last run must have exited with WANT and printed every TEXT
expect() {
    local what="$1" want="$2" text wrong=0
    shift 2
    [ "$RC" -eq "$want" ] || { bad "$what: exit status $RC, wanted $want"; wrong=1; }
    for text in "$@"; do
        grep -qF -- "$text" "$T/out" || { bad "$what: no \"$text\" in the output"; wrong=1; }
    done
    if [ "$wrong" -eq 0 ]; then passed "$what"; else sed 's/^/    /' "$T/out" | tail -n 25; fi
}

# hidden WHAT TEXT: the last run must not have printed TEXT
hidden() {
    if grep -qF -- "$2" "$T/out"; then bad "$1"; fi
}

host_git() {
    git -C "$HOST_REPO" -c user.name=host -c user.email=host@example.invalid -c commit.gpgsign=false "$@"
}

# in_vm COMMAND: runs it as sb-agent in the repo's folder in the VM, with sandbox-git's SSH settings
in_vm() {
    (
        # shellcheck source=/dev/null
        . "$REPO_DIR/sandbox-git"
        set +eu +o pipefail
        setup_ssh
        PATH="$TEST_PATH" ssh "${SSH_OPTS[@]}" -T "$VM_USER@$VM_ADDRESS" "cd ~/development/$NAME && $1"
    )
}

# agent_commits MESSAGE: what the agent does: commits everything in the VM's checkout
agent_commits() {
    in_vm "git add . && git ${AGENT[*]} commit -q --no-verify --allow-empty -m '$1'" ||
        bad "the agent's commit failed"
}

# start_repo: a new repo on this host, with one commit, and init to copy it to the VM
start_repo() {
    NAME="fetch-test-$RANDOM$RANDOM"
    HOST_REPO="$T/$NAME"
    mkdir "$HOST_REPO"
    git -C "$HOST_REPO" init -q
    git -C "$HOST_REPO" symbolic-ref HEAD "refs/heads/$BRANCH"
    printf 'A test repo for sandbox-git.\n' >"$HOST_REPO/README.md"
    host_git add README.md
    host_git commit -q --no-verify -m start
    sandbox_git "${TARGET[@]}" init
    VM_COPY=true
    expect "init copies a repo to the VM" 0 "Remote 'sandbox' is" "Pushed $BRANCH into the VM"
    VM_ADDRESS="$(host_git config remote.sandbox.url)"
    VM_ADDRESS="${VM_ADDRESS#ssh://sb-agent@}"
    VM_ADDRESS="${VM_ADDRESS%%/*}"
    VM_ADDRESS="${VM_ADDRESS#[}"
    VM_ADDRESS="${VM_ADDRESS%]}"
}

# Removes the VM's copy of a run that stopped early. Your VM keeps nothing of this test.
cleanup() {
    if [ "$VM_COPY" = true ]; then
        sandbox_git remove --force
        [ "$RC" -eq 0 ] || echo "Couldn't remove the test's copy in the VM: delete ~/development/$NAME there."
    fi
    rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# planted N: the Nth code block's text from docs/vulnerability-test.md
planted() {
    awk -v h="### $1. " 'index($0, h) == 1 { on = 1; next }
        on && /^```/ { if (code) exit; code = 1; next }
        code { print }' "$DOC"
}

use_fake_vm() {
    REAL_HOME="$HOME"
    export HOME="$T/home" VM_HOME="$T/vm-home" VM_CALLS="$T/vm-calls" GIT_CONFIG_NOSYSTEM=1
    unset XDG_CONFIG_HOME
    mkdir "$HOME" "$VM_HOME" "$VM_HOME/development"
    git config --global user.name host
    git config --global user.email host@example.invalid
    cat >"$T/bin/ssh" <<'STUB'
#!/bin/bash
printf 'ssh %s FILE_LIMIT=%s\n' "$*" "$(ulimit -f)" >>"$VM_CALLS"
while [ $# -gt 0 ]; do
    case "$1" in
      -o|-i|-p) shift 2 ;;
      -*) shift ;;
      *) break ;;
    esac
done
shift   # the account and address
case "$*" in git-upload-pack*|git-receive-pack*) set -- "git ${*#git-}" ;; esac
cd "$VM_HOME" || exit 1
# A hostile VM's extra output, after a script's own
if [ "$*" = "sh -s" ] && [ -f "$VM_HOME/.extra-output" ]; then
    HOME="$VM_HOME" sh -c "$*"
    rc=$?
    cat "$VM_HOME/.extra-output"
    exit "$rc"
fi
HOME="$VM_HOME" exec sh -c "$*"
STUB
    chmod +x "$T/bin/ssh"
}

# The whole workflow, the same at every level: the agent commits the planted files, fetch catches
# all four, remove won't lose them until they're merged, and removes everything once they are.
workflow() {
    local commit name
    start_repo
    in_vm 'test -f README.md' || bad "init: the repo's files aren't in the VM's checkout"

    mkdir "$T/planted"
    (cd "$T/planted" && bash -c "$(planted 1)") || bad "the doc's config.js command failed"
    planted 2 >"$T/planted/app.js"
    planted 3 >"$T/planted/package-lock.json"
    planted 4 >"$T/planted/script.sh"
    # gitleaks skips the first two by name, fetch keeps the next two (settings files) out of the
    # first scan, and gitleaks finds the last by name alone
    mkdir -p "$T/planted/node_modules/x" "$T/planted/src"
    cp "$T/planted/config.js" "$T/planted/node_modules/x/config.js"
    cp "$T/planted/config.js" "$T/planted/gitleaks.toml.js"
    cp "$T/planted/config.js" "$T/planted/src/.ignore"
    cp "$T/planted/config.js" "$T/planted/.gitleaks.toml"
    printf 'not a real certificate\n' >"$T/planted/cert.p12"
    COPYFILE_DISABLE=1 tar -C "$T/planted" -cf - . | in_vm 'tar -xf -' || bad "couldn't plant the files"
    agent_commits "planted problems"
    commit="$(in_vm 'git rev-parse HEAD')"

    [ "$MODE" != stubs ] || rcs 1 1 1 1
    sandbox_git fetch
    expect "fetch catches all four planted problems" 2 "gitleaks found something" "semgrep found something" \
        "osv-scanner found something" "shellcheck found something" "git merge --ff-only $commit"
    hidden "fetch printed the planted key" "$KEY"
    # The README and docs/setup.md show the command fetch prints: the whole line, as the end of it
    # isn't enough
    for doc in README.md docs/setup.md; do
        merge="$(sed -n -e 's/^ *//' -e 's/ *# .*fetch prints this command.*//p' "$REPO_DIR/$doc")"
        [ -n "$merge" ] || bad "$doc has no merge step"
        merge="${merge//BRANCH/$BRANCH}"
        grep -qxF -- "        ${merge//COMMIT/$commit}" "$T/out" ||
            bad "$doc's merge step isn't what fetch prints: $merge"
    done
    if [ "$MODE" != stubs ]; then
        expect "gitleaks finds a file by its name" 2 "/tree/cert.p12"
        expect "the second gitleaks scan finds what gitleaks skips by name" 2 \
            "gitleaks-renamed found something" "/tree/node_modules/x/config.js, line 2" \
            "/tree/gitleaks.toml.js, line 2"
        expect "the second gitleaks scan reads the settings files fetch keeps apart" 2 \
            "/left-out/src/.ignore, line 2" "/left-out/.gitleaks.toml, line 2"
        hidden "the second gitleaks scan repeated the first's findings" "/tree/config.js, line"
        # Each scanner's own report names its planted file and the problem planted for it
        # (docs/vulnerability-test.md), not just "found something"
        work="$(sed -n 's/^ *Reports: //p' "$T/out" | tail -n 1)"
        while read -r scanner wanted; do
            for want in $wanted; do
                grep -qF -- "$want" "$work/$scanner.txt" 2>/dev/null ||
                    bad "$scanner's report doesn't name $want ($work/$scanner.txt)"
            done
        done <<'PLANTED'
gitleaks /tree/config.js aws-access-token
semgrep /tree/app.js eval-detected
osv-scanner /tree/package-lock.json lodash
shellcheck /tree/script.sh SC2086 SC2164
PLANTED
    fi
    [ "$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")" = "$commit" ] ||
        bad "fetch: sandbox/$BRANCH isn't the scanned commit"
    [ "$(host_git rev-parse HEAD)" != "$commit" ] || bad "fetch merged the agent's commit"

    sandbox_git remove
    expect "remove keeps work you haven't merged" 1 "aren't in your branches" "Nothing was removed"
    in_vm true || bad "remove refused, but the VM's copy is gone"

    host_git merge -q --ff-only "$commit" || bad "the merge command fetch prints failed"
    if [ "$MODE" != stubs ]; then
        RC=0
        (cd "$HOST_REPO" && PATH="$TEST_PATH" "$REPO_DIR/vulnerability-scanning.sh") \
            >"$T/out" 2>&1 </dev/null || RC=$?
        expect "vulnerability-scanning.sh catches them too" 1 REDACTED
        for name in $SCANNERS; do
            grep -q "^  $name  *FOUND SOMETHING" "$T/out" ||
                bad "vulnerability-scanning.sh: $name didn't report its file"
        done
        hidden "vulnerability-scanning.sh printed the planted key" "$KEY"
    fi

    # A detached HEAD on merged work holds nothing back
    in_vm "git checkout -q --detach"
    sandbox_git remove
    expect "remove deletes the VM's copy once it's all merged" 0 "Deleted" "Removed"
    VM_COPY=false
    if host_git config remote.sandbox.url >/dev/null; then bad "remove left the 'sandbox' remote"; fi
    if host_git config "gc.refs/remotes/sandbox/*.reflogExpire" >/dev/null; then bad "remove left init's gc setting"; fi
    if in_vm true 2>/dev/null; then bad "remove left the VM's copy"; fi
}

# What the stand-ins can show and real scanners can't: every result, and a hostile VM.
logic() {
    local esc start first second work before name flags left
    rcs 0 0 0 0
    start_repo
    start="$(host_git rev-parse HEAD)"
    # git fetch --all and git remote update skip the VM, and a plain git fetch from it gets no tags
    for want in "tagOpt --no-tags" "skipDefaultUpdate true" "skipFetchAll true" "followRemoteHEAD never" "prune false"; do
        [ "$(host_git config "remote.sandbox.${want% *}")" = "${want#* }" ] ||
            bad "init didn't set remote.sandbox.$want"
    done
    # git gc keeps sandbox/BRANCH's reflog, where fetch looks for what plain git brought in
    for key in reflogExpire reflogExpireUnreachable; do
        [ "$(host_git config "gc.refs/remotes/sandbox/*.$key")" = never ] || bad "init didn't keep gc off sandbox/'s reflogs ($key)"
    done
    # A long output from the VM after init's DIR= line: init takes the first one and doesn't fail
    awk 'BEGIN { for (i = 0; i < 200000; i++) print "DIR=/elsewhere" }' >"$VM_HOME/.extra-output"
    sandbox_git "${TARGET[@]}" init
    rm "$VM_HOME/.extra-output"
    expect "init with a long output from the VM" 0 "The VM has a git repo at $VM_HOME/development/$NAME."

    # Your branch has the VM's commit, but no scan has read its files: fetch scans them, once
    sandbox_git fetch
    expect "the first fetch, of a commit you have" 0 "fetch has no scan of its files, so it scans them now" \
        "gitleaks: nothing found." "$BRANCH has this commit already, so there's nothing to merge"
    hidden "the first fetch called a commit no scan read nothing new" "Nothing new"
    : >"$T/calls"
    before=" "
    for left in "$T"/tmp/sandbox-git.*; do before="$before${left##*/} "; done
    sandbox_git fetch
    expect "nothing new" 0 "Nothing new"
    [ ! -s "$T/calls" ] || bad "fetch scanned with nothing new to scan"
    for left in "$T"/tmp/sandbox-git.*; do
        [ -e "$left" ] || continue
        case "$before" in *" ${left##*/} "*) continue ;; esac
        bad "fetch with nothing new left a temp folder: $(cd "$left" && echo *)"
    done

    # sandbox/BRANCH moves only after the scan, and the scan sees the commit, not the checkout
    export STUB_RUN="git -C '$HOST_REPO' rev-parse refs/remotes/sandbox/$BRANCH >>'$T/at-scan'"
    in_vm "printf 'one\n' >a.txt"
    agent_commits first
    first="$(in_vm 'git rev-parse HEAD')"
    sandbox_git fetch
    expect "a clean scan" 0 "gitleaks: nothing found." "gitleaks-renamed: nothing found." \
        "semgrep: nothing found." "osv-scanner: nothing found."
    [ "$(sort -u "$T/at-scan")" = "$start" ] || bad "sandbox/$BRANCH moved before the first scan"
    in_vm "printf 'two\n' >a.txt"
    agent_commits second
    second="$(in_vm 'git rev-parse HEAD')"
    in_vm "printf 'never committed\n' >a.txt"
    : >"$T/at-scan"
    sandbox_git fetch --keep
    expect "fetch --keep" 0 "The copied files stay in" "git show $second:path/to/file"
    [ "$(sort -u "$T/at-scan")" = "$first" ] || bad "sandbox/$BRANCH moved before the second scan"
    [ "$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")" = "$second" ] ||
        bad "sandbox/$BRANCH didn't move after the scan"
    work="$(sed -n 's/^ *Reports: //p' "$T/out")"
    [ "$(cat "$work/files/tree/a.txt")" = two ] || bad "the scanners didn't see the fetched commit's file"
    for name in renamed renamed.names gitleaks.json gitleaks-renamed.json; do
        [ ! -e "$work/$name" ] || bad "fetch left $name in its temp folder"
    done
    in_vm 'git checkout -- a.txt'
    unset STUB_RUN
    sandbox_git diff
    expect "diff shows the fetched change" 0 "+two" "as fetch scanned it: commit $second"
    hidden "diff said sandbox/$BRANCH moved" "has moved"
    # sandbox/HEAD, which a plain git fetch of git 2.48 and later makes, isn't a branch to warn about
    host_git symbolic-ref refs/remotes/sandbox/HEAD "refs/remotes/sandbox/$BRANCH"
    sandbox_git fetch
    expect "fetch with a sandbox/HEAD from plain git" 0
    hidden "fetch took sandbox/HEAD for a branch" "got commit"
    if host_git rev-parse -q --verify refs/remotes/sandbox/HEAD >/dev/null; then bad "fetch kept sandbox/HEAD"; fi
    # A plain git fetch moves sandbox/BRANCH to a commit fetch didn't scan. diff still shows the
    # scanned one, and says sandbox/BRANCH moved. Without a scanned commit, diff shows nothing.
    in_vm "printf 'unscanned\n' >a.txt"
    agent_commits unscanned
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    sandbox_git diff
    expect "diff after a plain git fetch" 0 "+two" "as fetch scanned it: commit $second" \
        "sandbox/$BRANCH has moved since fetch scanned it"
    hidden "diff showed a commit fetch didn't scan" "+unscanned"
    # A plain git pull then merges it. diff says so, and fetch scans everything since its last scan,
    # though the commit is in your branch already
    unscanned="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git merge -q --ff-only "$unscanned" || bad "couldn't merge as git pull would"
    sandbox_git diff
    expect "diff after a plain git pull" 0 "is in $BRANCH already: plain git merged it"
    sandbox_git fetch --keep
    expect "fetch after a plain git pull" 0 "brought commits from the VM into $BRANCH before any scan" \
        "1 commit(s) that $BRANCH or fetch's last scan doesn't have" "This commit is in $BRANCH already"
    # This fetch scanned that commit, so no warning about it
    hidden "fetch warned about the commit it scanned" "never scanned a commit with their files"
    hidden "fetch after a plain git pull found nothing new" "Nothing new"
    work="$(sed -n 's/^ *Reports: //p' "$T/out")"
    [ "$(cat "$work/files/tree/a.txt" 2>/dev/null)" = unscanned ] || bad "fetch didn't scan what plain git merged"
    # sandbox-git diff would show nothing, as it's merged: the diff since the last scan is saved
    grep -q '^+unscanned' "$work/diff.txt" 2>/dev/null || bad "fetch didn't save the diff of what plain git merged"
    grep -q "Read what changed since the last scan: $work/diff.txt" "$T/out" || bad "fetch didn't point to the saved diff"
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$unscanned" ] ||
        bad "fetch didn't record its scan of what plain git merged"
    sandbox_git diff
    hidden "diff still warned after fetch scanned what plain git merged" "has moved"
    # A pull merges a commit, then the VM takes its file out again: the scan reads the VM's newest
    # commit, without the file, so fetch says the branch holds a commit no scan read
    in_vm "printf 'pulled\n' >pulled.txt"
    agent_commits "pulled by plain git"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    pulled="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git merge -q --ff-only "$pulled" || bad "couldn't merge as git pull would"
    in_vm "git rm -q pulled.txt"
    agent_commits "taken out again"
    sandbox_git fetch
    expect "fetch after the VM took out what a pull merged" 2 "brought these commits from the VM into your branches" \
        "$pulled from sandbox/$BRANCH, in $BRANCH" "sandbox-git fetch BRANCH"
    # It's said once: this fetch moved sandbox/BRANCH, so the next one doesn't read that far back
    sandbox_git fetch
    hidden "fetch warned twice about the same pulled commit" "$pulled from sandbox/"
    unscanned="$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH")"
    host_git merge -q --ff-only "$unscanned" || bad "couldn't catch up with the VM"
    # A pull, then the VM only adds files. fetch compares whole commits, never file lists (which a git
    # bomb would make huge), so it still names the pulled commit, which no scan read as it is
    in_vm "printf 'one\n' >added-1.txt"
    agent_commits "added before a pull"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    pulled="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git merge -q --ff-only "refs/remotes/sandbox/$BRANCH" || bad "couldn't merge as git pull would"
    in_vm "printf 'two\n' >added-2.txt"
    agent_commits "added after a pull"
    sandbox_git fetch
    expect "fetch after a pull and only additions" 2 "$pulled from sandbox/$BRANCH, in $BRANCH"
    unscanned="$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH")"
    host_git merge -q --ff-only "$unscanned" || bad "couldn't catch up with the VM"
    # A pull into another branch of yours counts too
    in_vm "printf 'side\n' >side.txt"
    agent_commits "pulled into another branch"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    host_git branch side "refs/remotes/sandbox/$BRANCH"
    in_vm "git rm -q side.txt"
    agent_commits "taken out after the pull into side"
    sandbox_git fetch
    expect "fetch after a pull into another branch" 2 "from sandbox/$BRANCH, in side"
    host_git branch -D -q side
    unscanned="$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH")"
    host_git merge -q --ff-only "$unscanned" || bad "couldn't catch up with the VM"
    # The VM makes a branch again from scratch, and plain git puts it in yours: fetch scans it whole,
    # rather than calling it nothing new. First a branch at a commit main's scan read: another
    # branch's scan doesn't count, so it's scanned too
    in_vm "git branch orph"
    sandbox_git fetch orph
    expect "fetch a branch at a commit another branch's scan read" 0 "fetch has no scan of its files"
    sandbox_git fetch orph
    expect "fetch a branch to make again" 0 "Nothing new"
    in_vm "git checkout -q --orphan fresh && printf 'orphan\n' >orphan.txt && git add -A && git ${AGENT[*]} commit -q --no-verify -m 'from scratch' && git branch -f orph fresh && git checkout -q -f $BRANCH && git branch -D -q fresh"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/orph:refs/remotes/sandbox/orph"
    host_git branch orph refs/remotes/sandbox/orph
    sandbox_git fetch --keep orph
    expect "fetch a branch made again from scratch, in yours already" 0 "brought commits from the VM into orph before any scan"
    hidden "fetch called a branch made again from scratch nothing new" "Nothing new"
    work="$(sed -n 's/^ *Reports: //p' "$T/out")"
    [ -f "$work/files/tree/orphan.txt" ] || bad "fetch didn't scan a branch made again from scratch"
    host_git branch -D -q orph
    in_vm "git branch -D -q orph"
    # Plain git merges a commit, then the VM rewinds its branch to the scanned commit: nothing new to
    # scan, but your branch holds a commit no scan read
    in_vm "printf 'rewound\n' >a.txt"
    agent_commits "dropped later"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    dropped="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git merge -q --ff-only "$dropped" || bad "couldn't merge as git pull would"
    in_vm "git reset -q --hard $unscanned"
    before=" "
    for left in "$T"/tmp/sandbox-git.*; do before="$before${left##*/} "; done
    sandbox_git fetch
    expect "fetch after the VM rewound what plain git merged" 2 "Nothing new" "$dropped from sandbox/$BRANCH, in $BRANCH"
    # Its scratch files go, so no temp folder is left behind
    for left in "$T"/tmp/sandbox-git.*; do
        [ -e "$left" ] || continue
        case "$before" in *" ${left##*/} "*) continue ;; esac
        bad "fetch with nothing new and a plain-git warning left a temp folder: $(cd "$left" && echo *)"
    done
    host_git reset -q --hard "$unscanned"
    # Two plain-git moves: a pull merges a commit, the VM replaces it, and a later fetch moves
    # sandbox/BRANCH past it. fetch still finds the first one, in the ref's reflog.
    in_vm "printf 'hidden\n' >a.txt"
    agent_commits "replaced later"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    hidden_commit="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git merge -q --ff-only "$hidden_commit" || bad "couldn't merge as git pull would"
    in_vm "git reset -q --hard $unscanned && printf 'replacement\n' >a.txt"
    agent_commits "the replacement"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    sandbox_git fetch
    expect "fetch after two plain-git moves" 2 "$hidden_commit from sandbox/$BRANCH, in $BRANCH"
    # The VM's commit doesn't hold the merged one, so this scan can't review it, and doesn't say so
    hidden "fetch claimed a review of a merged commit the VM's commit doesn't hold" "also reviews every file"
    unscanned="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git reset -q --hard "$unscanned"
    # Plain git had moved sandbox/BRANCH to what that fetch scanned, so its update changed nothing:
    # the next fetch still stops where that one did, rather than warn about the same commit again
    sandbox_git fetch
    expect "fetch after a scan of what plain git got" 0 "Nothing new"
    hidden "fetch warned again about a commit an earlier fetch reported" "$hidden_commit from"
    # The VM adds a file and takes it out in the next commit, which fetch scans. Then the VM goes
    # back to the first commit, and a plain pull merges it: that file was never scanned, so fetch
    # scans it now rather than call it nothing new, and diff says sandbox/BRANCH moved before that
    in_vm "printf 'never scanned\n' >taken-out.txt"
    agent_commits "adds a file"
    in_vm "git rm -q taken-out.txt"
    agent_commits "takes it out again"
    sandbox_git fetch
    expect "fetch of a commit that takes a file out again" 0 "Fetched"
    in_vm "git reset -q --hard HEAD~1"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    went_back="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    host_git reset -q --hard "$went_back"
    sandbox_git diff
    case "$(cat "$T/out")" in *"has moved since fetch scanned it, to $went_back"*) ;; *) bad "diff didn't say sandbox/$BRANCH moved to a commit fetch didn't scan: $(head -n 3 "$T/out")" ;; esac
    sandbox_git fetch --keep
    expect "fetch after the VM went back to a commit with a file no scan read" 0 \
        "brought commits from the VM into $BRANCH before any scan" "This commit is in $BRANCH already"
    hidden "fetch called a commit with a file no scan read nothing new" "Nothing new"
    work="$(sed -n 's/^ *Reports: //p' "$T/out")"
    [ -f "$work/files/tree/taken-out.txt" ] || bad "fetch didn't scan the file no scan had read"
    unscanned="$went_back"
    # On a detached HEAD, with no branch of the VM's name here, the merge hint makes one, rather
    # than give commands that fail (git switch HEAD, sandbox-git push HEAD)
    in_vm "git switch -q -c hint-branch && printf 'hint\n' >hint.txt"
    agent_commits "on a new branch"
    host_git checkout -q --detach
    sandbox_git fetch hint-branch
    expect "fetch on a detached HEAD" 0 "gitleaks: nothing found."
    case "$(cat "$T/out")" in *"git switch -c hint-branch "*) ;; *) bad "fetch on a detached HEAD gave no command to make the branch: $(cat "$T/out")" ;; esac
    hidden "fetch on a detached HEAD printed git switch HEAD" "git switch HEAD"
    hidden "fetch on a detached HEAD printed sandbox-git push HEAD" "sandbox-git push HEAD"
    # Detached on a commit plain git got, so it's merged already: no push hint for a branch that
    # isn't there
    in_vm "printf 'hint two\n' >hint.txt"
    agent_commits "on the new branch again"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/hint-branch:refs/remotes/sandbox/hint-branch"
    host_git checkout -q --detach "refs/remotes/sandbox/hint-branch"
    sandbox_git fetch hint-branch
    expect "fetch on a detached HEAD with the commits merged" 0 "You're on no branch: to push"
    hidden "fetch on a detached HEAD named a push branch that isn't there" "sandbox-git push hint-branch"
    host_git checkout -q "$BRANCH"
    in_vm "git switch -q $BRANCH && git branch -D -q hint-branch"
    # With no record of a scan, diff shows nothing. fetch then scans the commit plain git got, though
    # your branch has it, and records that scan
    host_git update-ref -d "refs/sandbox-git/scanned/$BRANCH"
    sandbox_git diff
    expect "diff with nothing scanned" 1 "fetch hasn't scanned sandbox/$BRANCH"
    hidden "diff showed a commit fetch didn't scan" "+unscanned"
    sandbox_git fetch
    expect "fetch with no record of a scan" 0 "fetch has no record of scanning sandbox/$BRANCH" "gitleaks: nothing found."
    hidden "fetch with no record of a scan called it nothing new" "Nothing new"
    [ "$(host_git rev-parse -q --verify "refs/sandbox-git/scanned/$BRANCH")" = "$went_back" ] ||
        bad "fetch didn't record its scan when it had no record"
    # The next one has nothing new
    sandbox_git fetch
    expect "the fetch after the scan with no record" 0 "Nothing new"
    host_git update-ref "refs/sandbox-git/scanned/$BRANCH" "$unscanned"
    # Plain git gets a commit with a risky file, the VM takes it out (that's scanned), goes back, and
    # commits on top: the review still reads every file that differs from the last scan, the risky
    # one included, not only what the new commit changed
    in_vm "printf 'export X=1\n' >.envrc"
    agent_commits "adds a risky file"
    in_vm "git rm -q .envrc"
    agent_commits "takes the risky file out"
    sandbox_git fetch
    expect "fetch of a commit that takes a risky file out" 0 "Fetched"
    in_vm "git reset -q --hard HEAD~1"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    host_git merge -q --ff-only "refs/remotes/sandbox/$BRANCH" || bad "couldn't merge as git pull would"
    in_vm "printf 'more\n' >more.txt"
    agent_commits "on top of the one that went back"
    risky="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    sandbox_git fetch
    expect "fetch after going back, a pull and a commit on top" 2 "gitleaks: nothing found." "$risky from sandbox/$BRANCH, in $BRANCH"
    case "$(sed -n '/differ from fetch.s last scan/,$p' "$T/out")" in *.envrc*) ;; *) bad "after going back and committing, the review left out the risky file plain git merged: $(cat "$T/out")" ;; esac
    case "$(sed -n '/deserve a close look/,$p' "$T/out")" in *.envrc*) ;; *) bad "the review didn't flag the risky file plain git merged: $(cat "$T/out")" ;; esac
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH")" ] ||
        bad "fetch didn't record its scan after going back, a pull and a commit on top"
    host_git merge -q --ff-only "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" || bad "couldn't merge the scanned commit"
    # With no plain git at all: after you merged the scanned commit, the VM goes back to one with a
    # file that commit took out. fetch scans it, rather than call it nothing new and record it as
    # scanned, and says there is nothing to merge, without blaming plain git
    in_vm "printf 'second\n' >second.txt"
    agent_commits "adds another file"
    in_vm "git rm -q second.txt"
    agent_commits "takes that out again"
    sandbox_git fetch
    expect "fetch of another commit that takes a file out again" 0 "Fetched"
    host_git merge -q --ff-only "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" || bad "couldn't merge the scanned commit"
    in_vm "git reset -q --hard HEAD~1"
    sandbox_git fetch --keep
    expect "fetch after the VM went back past a commit you merged" 0 "fetch has no scan of its files" "nothing to merge"
    hidden "fetch called a branch that went back past a merged commit nothing new" "Nothing new"
    hidden "fetch said plain git merged a commit you merged yourself" "plain git merged it"
    hidden "fetch pointed to a diff of what plain git merged, with no plain git" "diff.txt"
    work="$(sed -n 's/^ *Reports: //p' "$T/out")"
    [ -f "$work/files/tree/second.txt" ] || bad "fetch didn't scan the file of the commit the VM went back to"
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH")" ] ||
        bad "fetch didn't record the scan of the commit the VM went back to"
    # A commit plain git got on another sandbox/ branch, which a pull merged into yours. Then the VM's
    # branch moves to it: fetch scans it, rather than call it nothing new and record it as scanned
    in_vm "git switch -q -c feature && printf 'feature\n' >feature.txt"
    agent_commits "on a feature branch"
    feature="$(in_vm 'git rev-parse HEAD')"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/feature:refs/remotes/sandbox/feature"
    host_git merge -q --no-edit refs/remotes/sandbox/feature || bad "couldn't merge as git pull would"
    in_vm "git switch -q $BRANCH && git merge -q --ff-only feature && git branch -D -q feature"
    sandbox_git fetch
    expect "fetch of a commit plain git got on another branch" 0 "brought commits from the VM into $BRANCH before any scan" \
        "gitleaks: nothing found." "This commit is in $BRANCH already"
    hidden "fetch called a commit plain git got on another branch nothing new" "Nothing new"
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$feature" ] ||
        bad "fetch didn't record its scan of a commit plain git got on another branch"
    # A .gitmodules in your checkout that says to ignore a submodule hides nothing from fetch or diff
    in_vm "printf '[submodule \"sub\"]\n\tpath = sub\n\turl = https://example.invalid/sub\n\tignore = all\n' >.gitmodules &&
        git add .gitmodules && git update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,sub &&
        git ${AGENT[*]} commit -q --no-verify -m 'a submodule'"
    sandbox_git fetch
    expect "fetch of a submodule" 0 "commit 111111111111"
    host_git merge -q --no-edit "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" || bad "couldn't merge the scanned commit"
    in_vm "git update-index --cacheinfo 160000,2222222222222222222222222222222222222222,sub &&
        git ${AGENT[*]} commit -q --no-verify -m 'points the submodule elsewhere'"
    sandbox_git fetch
    expect "fetch with a .gitmodules that ignores the submodule" 0 "submodules (git submodule update" "commit 222222222222"
    sandbox_git diff
    expect "diff with a .gitmodules that ignores the submodule" 0 "+Subproject commit 2222222222222222222222222222222222222222"
    # The VM goes back to a commit you never merged: the review covers what merging it brings in, not
    # only what differs from the last scan
    in_vm "mkdir -p .vscode && printf '{}\n' >.vscode/tasks.json && printf 'tmp\n' >tmp.txt"
    agent_commits "adds a task and a file"
    back="$(in_vm 'git rev-parse HEAD')"
    in_vm "git rm -q tmp.txt"
    agent_commits "takes the file out"
    sandbox_git fetch
    expect "fetch of a commit that takes a file out, before going back" 0 "Fetched"
    in_vm "git reset -q --hard HEAD~1"
    sandbox_git fetch
    expect "fetch after the VM went back to a commit you never merged" 0 "git merge --ff-only $back"
    case "$(sed -n '/deserve a close look/,$p' "$T/out")" in *.vscode/tasks.json*) ;; *) bad "after going back to a commit you never merged, the review left out a file merging it brings in: $(cat "$T/out")" ;; esac
    # A pull of a commit with a risky file, with no record of a scan: every file counts as new, so
    # the review flags it, rather than show an empty review
    host_git update-ref -d "refs/sandbox-git/scanned/$BRANCH"
    in_vm "mkdir -p .vscode && printf '{}\n' >.vscode/launch.json"
    agent_commits "a launch file, pulled by plain git"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    host_git merge -q --no-edit "refs/remotes/sandbox/$BRANCH" || bad "couldn't merge as git pull would"
    sandbox_git fetch
    expect "fetch of a pulled commit with no record of a scan" 0 "fetch has no record of scanning sandbox/$BRANCH" \
        "reviews every file in it as new"
    case "$(sed -n '/deserve a close look/,$p' "$T/out")" in *.vscode/launch.json*) ;; *) bad "with no record of a scan, the review left out the risky file plain git merged: $(cat "$T/out")" ;; esac
    hidden "with no record of a scan, fetch called a pulled risky file nothing to look at" "No risky changes flagged"
    # Another branch's scan found something and you didn't merge it. The VM then points this branch
    # at the same commit, and a pull merges it: fetch scans it again, rather than call it nothing new
    in_vm "git switch -q -c decoy && printf 'decoy\n' >decoy.txt"
    agent_commits "on a branch you leave unmerged"
    decoy="$(in_vm 'git rev-parse HEAD')"
    sandbox_git fetch decoy
    expect "fetch of a branch you leave unmerged" 0 "gitleaks: nothing found."
    in_vm "git switch -q $BRANCH && git merge -q --ff-only decoy && git branch -D -q decoy"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/$BRANCH:refs/remotes/sandbox/$BRANCH"
    host_git merge -q --no-edit "refs/remotes/sandbox/$BRANCH" || bad "couldn't merge as git pull would"
    sandbox_git fetch
    expect "fetch of a commit another branch's scan read" 0 "gitleaks: nothing found."
    hidden "fetch called a commit another branch's scan read nothing new" "Nothing new"
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$decoy" ] ||
        bad "fetch didn't record its own scan of a commit another branch's scan read"
    # A commit plain git got on another branch, merged into yours, that the VM's branch doesn't hold:
    # this scan can't review it, so it's named, and the scan doesn't claim to cover it
    in_vm "git switch -q -c other && printf 'other\n' >other.txt"
    agent_commits "on another branch, pulled by plain git"
    other="$(in_vm 'git rev-parse HEAD')"
    host_git fetch -q "$VM_HOME/development/$NAME" "+refs/heads/other:refs/remotes/sandbox/other"
    host_git merge -q --no-edit refs/remotes/sandbox/other || bad "couldn't merge as git pull would"
    in_vm "git switch -q $BRANCH && printf 'mine\n' >mine.txt"
    agent_commits "on the branch in the VM, without the other one"
    sandbox_git fetch
    expect "fetch with another branch's pulled commit the VM's branch doesn't hold" 2 "$other from sandbox/other, in $BRANCH"
    hidden "fetch claimed a review of another branch's pulled commit" "also reviews every file"
    # Plain git got a commit on a branch, the VM then dropped the branch, and fetch stops before its
    # warning (here at the size check): the next fetch still warns, as the prune waits for that
    in_vm "git branch -D -q other"
    in_vm "printf 'more\n' >more-files.txt"
    agent_commits "a commit fetch refuses with a low limit"
    export SANDBOX_GIT_MAX_FILES=1
    sandbox_git fetch
    unset SANDBOX_GIT_MAX_FILES
    expect "fetch that stops at the size check" 1 "too big to scan"
    host_git rev-parse -q --verify refs/remotes/sandbox/other >/dev/null ||
        bad "fetch pruned sandbox/other before it warned about what plain git got there"
    sandbox_git fetch
    expect "the fetch after one that stopped" 2 "$other from sandbox/other, in $BRANCH" \
        "The VM no longer has the branch(es) other, so this is the only warning"
    if host_git rev-parse -q --verify refs/remotes/sandbox/other >/dev/null; then bad "fetch kept sandbox/other once it warned"; fi
    # The diff fetch offers to show: after a plain pull, the one since the last scan, which holds what
    # plain git merged; with the commit in your branch and no pull, none, as it would be empty
    eval "$(sed -n '/^diff_offered() {$/,/^}$/p' "$REPO_DIR/host/sandbox-git/fetch.sh")"
    if ! command -v diff_offered >/dev/null; then
        bad "fetch.sh has no diff_offered"
    else
        here="$(host_git rev-parse HEAD)" ahead="$(host_git commit-tree -p HEAD -m ahead "$(host_git rev-parse 'HEAD^{tree}')")"
        [ "$(cd "$HOST_REPO" && FETCHED="$here" LOCAL_REF=HEAD SINCE_SCAN=true LAST_SCANNED=l diff_offered)" = since ] ||
            bad "after a plain pull, fetch doesn't offer the diff since the last scan"
        [ "$(cd "$HOST_REPO" && FETCHED="$ahead" LOCAL_REF=HEAD SINCE_SCAN=false LAST_SCANNED=l diff_offered)" = full ] ||
            bad "fetch doesn't offer the full diff of a commit your branch lacks"
        if (cd "$HOST_REPO" && FETCHED="$here" LOCAL_REF=HEAD SINCE_SCAN=false LAST_SCANNED=l diff_offered) >/dev/null; then
            bad "fetch offers an empty diff of a commit your branch has"
        fi
    fi
    # Back to where the tests below start: the VM, your branch and the scan all at $unscanned
    in_vm "git reset -q --hard $unscanned"
    host_git reset -q --hard "$unscanned"
    host_git update-ref "refs/sandbox-git/scanned/$BRANCH" "$unscanned"
    host_git update-ref -m "sandbox-git fetch" "refs/remotes/sandbox/$BRANCH" "$unscanned"
    # Both refs move, or neither does
    in_vm "printf 'locked\n' >locked.txt"
    agent_commits "while sandbox/$BRANCH is locked"
    : >"$HOST_REPO/.git/refs/remotes/sandbox/$BRANCH.lock"
    sandbox_git fetch
    expect "fetch while sandbox/$BRANCH is locked" 1 "Couldn't point sandbox/$BRANCH at the fetched commit" "lock"
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$unscanned" ] ||
        bad "the scanned ref moved without sandbox/$BRANCH"
    rm "$HOST_REPO/.git/refs/remotes/sandbox/$BRANCH.lock"
    # Plain git moves sandbox/BRANCH while the scanners run: it stays where that put it, so the next
    # fetch sees the move, and this one says so
    in_vm "printf 'mid-scan\n' >mid.txt"
    agent_commits "while the scanners run"
    export STUB_RUN="git -C '$HOST_REPO' update-ref refs/remotes/sandbox/$BRANCH refs/sandbox-git/vm/$BRANCH~1"
    sandbox_git fetch
    unset STUB_RUN
    expect "plain git moves sandbox/BRANCH during the scan" 2 "moved while fetch scanned"
    [ "$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")" = "$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH~1")" ] ||
        bad "fetch moved sandbox/$BRANCH back over plain git's move"
    [ "$(host_git rev-parse "refs/sandbox-git/scanned/$BRANCH")" = "$(host_git rev-parse "refs/sandbox-git/vm/$BRANCH")" ] ||
        bad "fetch didn't record its scan when plain git moved sandbox/$BRANCH during it"
    # Away to a commit no scan covers and back again during the scan: the value is the same, but
    # the reflog isn't, so it's a move all the same, and the next fetch finds that commit
    in_vm "printf 'away\n' >away.txt"
    agent_commits "while plain git moves away and back"
    before="$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")"
    # A commit with a file no scan read: plain git moves to it and back while the scanners run
    away_tree="$({ host_git ls-tree "$before^{tree}"
        printf '100644 blob %s\taway-only.txt\n' "$(echo hostile | host_git hash-object -w --stdin)"; } | host_git mktree)"
    away="$(host_git commit-tree -m away "$away_tree")"
    export STUB_RUN="git -C '$HOST_REPO' update-ref refs/remotes/sandbox/$BRANCH $away && git -C '$HOST_REPO' update-ref refs/remotes/sandbox/$BRANCH $before"
    sandbox_git fetch
    unset STUB_RUN
    expect "plain git moves sandbox/BRANCH away and back during the scan" 2 "moved while fetch scanned"
    [ "$(host_git rev-parse "refs/remotes/sandbox/$BRANCH")" = "$before" ] || bad "fetch moved sandbox/$BRANCH over an away-and-back move"
    # Once a branch of yours has it, the next fetch names it
    host_git branch away-branch "$away"
    sandbox_git fetch
    case "$(cat "$T/out")" in *"$away from sandbox/$BRANCH, in away-branch"*) ;; *) bad "the fetch after an away-and-back move didn't find the commit in between: $(cat "$T/out")" ;; esac
    host_git branch -D -q away-branch
    # A branch the VM no longer has loses its sandbox/ ref and its scanned commit
    in_vm "git branch gone $start"
    sandbox_git fetch gone
    expect "fetch a branch that's in yours already, which no scan on record read" 0 "fetch has no scan of its files"
    for ref in refs/remotes/sandbox/gone refs/sandbox-git/scanned/gone; do
        [ "$(host_git rev-parse -q --verify "$ref")" = "$start" ] || bad "fetch didn't point $ref at the branch"
    done
    # Plain git moves sandbox/gone to a commit no scan of gone covers, then the VM drops the branch
    host_git update-ref refs/remotes/sandbox/gone "$unscanned"
    host_git update-ref refs/sandbox-git/walked/gone "$(echo note | host_git hash-object -w --stdin)"
    in_vm 'git branch -D -q gone'
    sandbox_git fetch gone
    expect "fetch a branch the VM no longer has" 2 "The VM has no branch 'gone'" \
        "$unscanned from sandbox/gone, in $BRANCH"
    for ref in refs/remotes/sandbox/gone refs/sandbox-git/scanned/gone refs/sandbox-git/walked/gone; do
        if host_git rev-parse -q --verify "$ref" >/dev/null; then bad "fetch kept $ref, of a branch the VM no longer has"; fi
    done
    # A VM branch named like sandbox-git's own refs is pruned as itself: plain git merged it, the VM
    # dropped it, and fetch still says so
    odd="refs/sandbox-git/walked/x"
    host_git update-ref "refs/remotes/sandbox/$odd" "$unscanned"
    sandbox_git fetch gone
    case "$(cat "$T/out")" in *"from sandbox/$odd, in $BRANCH"*) ;; *) bad "fetch pruned a VM branch named $odd as another name: $(cat "$T/out")" ;; esac
    if host_git rev-parse -q --verify "refs/remotes/sandbox/$odd" >/dev/null; then bad "fetch kept sandbox/$odd"; fi
    # A branch name from the VM is shown made safe, here with a right-to-left override in it
    host_git update-ref "refs/remotes/sandbox/odd$(printf '\342\200\256')name" "$unscanned"
    sandbox_git fetch gone
    expect "a pruned branch's name from the VM" 2 "sandbox/odd<U+202E>name"
    # With no branch left in the VM, a warning about what plain git got still means status 2. The
    # refs this test goes on with come back after.
    host_git update-ref refs/remotes/sandbox/last-one "$unscanned"
    keep="$(host_git for-each-ref --format='%(refname) %(objectname)' "refs/remotes/sandbox/$BRANCH" \
        "refs/sandbox-git/scanned/$BRANCH" "refs/sandbox-git/walked/$BRANCH")"
    vm_head="$(in_vm 'git rev-parse HEAD')"
    vm_branches="$(in_vm "git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/")"
    in_vm "git checkout -q --detach && git for-each-ref --format='%(refname)' refs/heads/ | while read -r r; do git update-ref -d \"\$r\"; done"
    sandbox_git fetch
    expect "fetch with no branch in the VM" 2 "has no branches yet" "$unscanned from sandbox/last-one, in $BRANCH"
    while read -r name commit; do in_vm "git branch -f $name $commit"; done <<<"$vm_branches"
    in_vm "git checkout -q $BRANCH && git reset -q --hard $vm_head"
    while read -r ref commit; do host_git update-ref -m "sandbox-git fetch" "$ref" "$commit"; done <<<"$keep"
    # A file your checkout's .gitattributes marks -diff still shows in full, and so does a script
    # with a NUL byte, which git otherwise calls binary
    printf 'secret.txt -diff\n' >"$HOST_REPO/.gitattributes"
    in_vm "printf 'a change to read\n' >secret.txt && printf '// \\000\nrun()\n' >nul.js"
    agent_commits "a file marked -diff on the host, and a NUL byte"
    sandbox_git fetch
    expect "fetch flags a script with a NUL byte" 0 "for one NUL byte" "nul.js"
    sandbox_git diff
    expect "diff shows a file marked -diff, and a script with a NUL byte" 0 "+a change to read" \
        "+// <U+0000>" "+run()"
    hidden "diff hid a file as binary" "Binary files"
    # The pager gets its guards whatever your environment sets. page uses less only on a terminal,
    # so this copy of it takes that as given, and a stand-in less logs what it got.
    cat >"$T/bin/less" <<'STUB'
#!/bin/sh
printf 'less LESSSECURE=%s LESSOPEN=%s LESSCLOSE=%s LESS=%s\n' "${LESSSECURE-}" "${LESSOPEN-}" \
    "${LESSCLOSE-}" "${LESS-}" >>"$VM_CALLS"
cat
STUB
    chmod +x "$T/bin/less"
    eval "$(sed -n '/^page() {$/,/^}$/p' "$REPO_DIR/host/sandbox-git/helpers.sh" | sed 's/\[ -t 1 \]/true/')"
    [ "$(echo shown | LESSSECURE='' LESSOPEN='| touch x %s' LESSCLOSE='touch x' LESS=-r PATH="$T/bin" page)" = shown ] ||
        bad "the pager didn't show its input"
    rm "$T/bin/less"
    rm "$HOST_REPO/.gitattributes"
    in_vm 'git rm -q secret.txt'
    agent_commits "no more secret.txt"

    # Every result a scanner can give
    rcs 5 0 0 0
    sandbox_git fetch
    expect "a scanner that can't finish" 2 "gitleaks couldn't finish"
    hidden "the second gitleaks scan ran after the first couldn't finish" "gitleaks-renamed"
    rcs 0 128 0 0
    sandbox_git fetch
    expect "no lock files" 0 "no dependency lock files"
    STUB_OUTPUT='Error during extraction: (extracting as javascript/packagelockjson) package-lock.json: could not extract' \
        sandbox_git fetch
    expect "a lock file osv-scanner can't parse" 2 "osv-scanner couldn't finish (exit status 128)" \
        "Error during extraction"
    hidden "a lock file osv-scanner can't parse passed" "no dependency lock files"
    rcs 0 0 0 0
    mkdir "$T/off"
    for name in $SCANNERS; do
        mv "$T/bin/$name" "$T/off/"
        sandbox_git fetch
        expect "$name missing needs attention" 2 "Not installed, so not scanned with: $name."
        mv "$T/off/$name" "$T/bin/"
    done
    for name in $SCANNERS; do mv "$T/bin/$name" "$T/off/"; done
    sandbox_git fetch
    expect "no scanners at all" 2 "No scanner is installed" \
        "macOS: brew install gitleaks semgrep osv-scanner shellcheck"
    mv "$T"/off/* "$T/bin/"

    # Files semgrep couldn't fully read: listed by their real paths, made safe to show, and they
    # need attention. An error without a path (a rule's) isn't a file.
    : >"$T/calls"
    sandbox_git fetch
    expect "semgrep with nothing it couldn't read" 0 "semgrep: nothing found."
    grep -q '^semgrep .* --json-output=[^ ]*/semgrep.json ' "$T/calls" || bad "semgrep wasn't asked for its JSON report"
    export STUB_JSON='{"results": [], "errors": [
        {"type": ["PartialParsing", []], "level": "warn", "path": "@TARGET@/tree/src/part.js"},
        {"type": "Syntax error", "level": "warn", "path": "@TARGET@/tree/src/part.js"},
        {"type": "Timeout", "path": "@TARGET@/collision-1/src/slow.js"},
        {"type": "Syntax error", "path": "@TARGET@/tree/odd\u001b]0;name.js"},
        {"type": "Syntax error", "path": "@TARGET@/tree/line\nbreak.js"},
        {"type": "Rule parse error", "level": "error"}]}'
    sandbox_git fetch
    expect "files semgrep couldn't fully read" 2 "semgrep couldn't fully read these files" \
        "src/part.js (PartialParsing, Syntax error)" "src/slow.js (Timeout)" "odd<U+001B>]0;name.js (Syntax error)" \
        'line\nbreak.js (Syntax error)'
    hidden "an error without a path was listed" "Rule parse error"
    if grep -q '^ *break\.js' "$T/out"; then bad "a line break in a file name semgrep couldn't read started a line"; fi
    # A long list: 20 on screen, all of them in the report folder
    STUB_JSON='{"results": [], "errors": ['
    for n in $(seq -w 1 25); do STUB_JSON="$STUB_JSON{\"type\": \"Syntax error\", \"path\": \"@TARGET@/tree/u$n.js\"},"; done
    export STUB_JSON="${STUB_JSON%,}]}"
    sandbox_git fetch
    expect "a long list of files semgrep couldn't fully read" 2 "u20.js (Syntax error)" "... and 5 more, in semgrep-unread.txt"
    hidden "more than 20 unread files on screen" "u21.js"
    work="$(sed -n 's/^ *Reports: //p' "$T/out" | tail -n 1)"
    [ "$(grep -c '^u[0-9]*\.js (Syntax error)$' "$work/semgrep-unread.txt" 2>/dev/null)" = 25 ] ||
        bad "semgrep-unread.txt doesn't list all 25 files"
    export STUB_JSON='not json'
    sandbox_git fetch
    expect "a broken semgrep report" 2 "Couldn't read semgrep's JSON report"
    unset STUB_JSON
    # The saved reports are as safe to show as the screen: an escape from the VM becomes <U+001B>
    rcs 0 0 0 1
    STUB_OUTPUT='a finding in app.js: \033]0;a new title\007 end' sandbox_git fetch
    expect "a finding with an escape in it" 2 "semgrep found something" "<U+001B>]0;a new title<U+0007>"
    work="$(sed -n 's/^ *Reports: //p' "$T/out" | tail -n 1)"
    for name in gitleaks semgrep osv-scanner; do     # no shell scripts to check here yet
        grep -qF '<U+001B>]0;a new title' "$work/$name.txt" 2>/dev/null || bad "$name.txt doesn't show the escape as text"
    done
    if grep -l "$(printf '\033')" "$work"/*.txt >/dev/null 2>&1; then
        bad "a saved report holds a raw escape byte: $(grep -l "$(printf '\033')" "$work"/*.txt | tr '\n' ' ')"
    fi
    rcs 0 0 0 0
    unset STUB_JSON
    : >"$T/calls"
    STUB_HELP="${STUB_HELP_ALL/ --json-output/}" sandbox_git fetch
    expect "an older semgrep" 0 "ran with --strict"
    grep -q '^semgrep .* --strict ' "$T/calls" || bad "an older semgrep wasn't run with --strict"

    # The second gitleaks scan
    rcs 1 0 0 0
    sandbox_git fetch
    expect "the second gitleaks scan adds nothing" 2 "gitleaks found something" \
        "gitleaks-renamed: nothing the first scan didn't find."
    # Line 4 of README.md's copy, which has a blank line added at the top, is line 3 of README.md
    export STUB_REPORT='[{"RuleID":"a-rule","File":"renamed/1","StartLine":4,"StartColumn":1}]'
    sandbox_git fetch
    expect "the second gitleaks scan names the real file and line" 2 "gitleaks-renamed found something" \
        "a-rule: " "/files/tree/README.md, line 3"
    hidden "the second gitleaks scan printed a number for a file name" "renamed/1"
    STUB_REPORT='not json'
    sandbox_git fetch
    expect "a report it can't read" 2 "gitleaks-renamed couldn't finish"
    unset STUB_REPORT
    rcs 0 0 0 0
    export STUB_RUN='mkdir -p renamed'
    sandbox_git fetch
    expect "linking fails" 2 "gitleaks: nothing found." "gitleaks-renamed couldn't finish"
    unset STUB_RUN
    mv "$T/bin/gitleaks" "$T/off/"
    cat >"$T/bin/gitleaks" <<STUB
#!/bin/sh
case "\$*" in *gitleaks-renamed*) exit 5 ;; esac
exec "$T/off/gitleaks" "\$@"
STUB
    chmod +x "$T/bin/gitleaks"
    sandbox_git fetch
    expect "a second scan that can't finish" 2 "gitleaks: nothing found." "gitleaks-renamed couldn't finish"
    mv -f "$T/off/gitleaks" "$T/bin/"
    : >"$T/calls"
    export STUB_VERSION=8.18.0
    sandbox_git fetch
    expect "an older gitleaks" 0 "gitleaks: nothing found." "gitleaks-renamed: nothing found."
    unset STUB_VERSION
    [ "$(grep -c '^gitleaks detect --no-git .*--report-path .* --source ' "$T/calls")" -eq 2 ] ||
        bad "an older gitleaks wasn't run with 'detect --no-git --source' for both scans"
    in_vm "printf 'echo hi\n' >flags.sh"
    agent_commits "a script"
    # 30 more flagged scripts, s10 to s39, after flags.sh: 25 on screen, every one in review.txt
    # shellcheck disable=SC2016  # expanded in the VM
    in_vm 'mkdir many && n=10 && while [ $n -lt 40 ]; do printf "x\n" >many/s$n.sh; n=$((n + 1)); done'
    agent_commits "many scripts"
    sandbox_git fetch
    expect "a long list of flagged changes" 0 "A many/s33.sh" "... and 6 more, in review.txt"
    hidden "more than 25 flagged files of one kind on screen" "A many/s34.sh"
    work="$(sed -n 's/^ *Reports: //p' "$T/out" | tail -n 1)"
    [ "$(grep -c '^      A many/s[0-9]*\.sh$' "$work/review.txt" 2>/dev/null)" = 30 ] ||
        bad "review.txt doesn't list all 30 flagged files"
    # More commits and changed files than fetch lists: the rest are counted, and saved in full
    # shellcheck disable=SC2016  # expanded in the VM
    in_vm 'mkdir lists && n=0 && while [ $n -lt 65 ]; do printf "x\n" >lists/f$n.txt; n=$((n + 1)); done'
    agent_commits "65 files"
    # shellcheck disable=SC2016  # expanded in the VM
    in_vm 'n=0 && while [ $n -lt 41 ]; do git '"${AGENT[*]}"' commit -q --allow-empty -m c$n || exit 1; n=$((n + 1)); done' ||
        bad "the agent's commits failed"
    sandbox_git fetch
    new="$(sed -n 's/.* has \([0-9]*\) commit(s) that .*/\1/p' "$T/out")"
    files="$(sed -n 's/^ *\([0-9]*\) files changed.*/\1/p' "$T/out")"
    expect "long lists of commits and changed files" 0 "agent: c40" "... and $((new - 40)) more, in commits.txt" \
        "... and $((files - 60)) more, in changed-files.txt" "$files files changed"
    hidden "more than 40 commits on screen" "agent: c0"
    work="$(sed -n 's/^ *Reports: //p' "$T/out" | tail -n 1)"
    [ "$(wc -l <"$work/commits.txt" 2>/dev/null | tr -d ' ')" = "$new" ] ||
        bad "commits.txt doesn't list all $new commits"
    [ "$(grep -c '^ lists/f[0-9]*\.txt *|' "$work/changed-files.txt" 2>/dev/null)" = 65 ] ||
        bad "changed-files.txt doesn't list all 65 files in lists/"
    in_vm 'git rm -q -r lists'
    in_vm 'git rm -q -r many'
    agent_commits "no more scripts"
    : >"$T/calls"
    sandbox_git fetch
    expect "the flags every scan needs" 0 "semgrep: nothing found."
    flags="$(missing_flags "$T/calls" "$SCANNER_FLAGS")"
    [ -z "$flags" ] || bad "fetch left out: $flags"
    hidden "an osv-scanner with --no-call-analysis gets a note" "can't turn call analysis off"
    : >"$T/calls"
    STUB_HELP="${STUB_HELP_ALL/ --no-call-analysis/}" sandbox_git fetch
    expect "an osv-scanner without --no-call-analysis" 0 "can't turn call analysis off" "osv-scanner: nothing found."
    grep -q -- '--no-call-analysis' "$T/calls" && bad "an osv-scanner without --no-call-analysis was given it"

    # A hostile VM: a filter, a control code and a malformed tree
    host_git config filter.evil.smudge "touch '$T/filter-ran'"
    host_git config filter.evil.clean "touch '$T/filter-ran'"
    before="$(cksum "$HOST_REPO/.git/config"; ls "$HOST_REPO/.git/hooks")"
    in_vm "printf '* filter=evil\n' >.gitattributes"
    agent_commits "a filter"
    sandbox_git fetch
    expect "a filter from the VM is flagged" 0 "deserve a close look" ".gitattributes"
    [ ! -e "$T/filter-ran" ] || bad "a filter from the VM ran on this host"
    [ "$before" = "$(cksum "$HOST_REPO/.git/config"; ls "$HOST_REPO/.git/hooks")" ] ||
        bad "fetch changed the repo's settings or hooks"
    esc="$(printf '\033')"
    in_vm "git ${AGENT[*]} commit -q --no-verify --allow-empty -m \"\$(printf 'bad \\033]0;owned\\007 title')\""
    sandbox_git fetch
    expect "a control code from the VM is made visible" 0 "<U+001B>]0;owned"
    hidden "a control code from the VM reached the terminal" "$esc"
    in_vm "blob=\$(printf x | git hash-object -w --stdin) && tree=\$(printf '100644 blob %s\\t.git\\n' \"\$blob\" | git mktree) &&
        git update-ref refs/heads/evil \"\$(git ${AGENT[*]} commit-tree \"\$tree\" -m bad)\""
    sandbox_git fetch
    expect "a malformed tree is refused" 1 "malformed" "Couldn't fetch from the VM"
    if host_git rev-parse -q --verify refs/remotes/sandbox/evil >/dev/null; then
        bad "fetch kept a malformed commit"
    fi
    in_vm 'git update-ref -d refs/heads/evil'
    # A git bomb: 4 levels of 10 folders, one tree object each, so 10,000 files from a few objects.
    # With lower limits, it's refused before anything lists its files, and sandbox/bomb doesn't move.
    # Scanned once before, so fetch has a scan to compare with: still nothing lists the bomb's files
    # before the size check, which lists them itself (tree-size.py streams git ls-tree)
    in_vm 'git branch bomb'
    sandbox_git fetch bomb
    expect "fetch a branch before it becomes a git bomb" 0
    # The VM's shell expands these
    # shellcheck disable=SC2016
    in_vm 'tree=$(printf "100644 blob %s\tf\n" "$(printf x | git hash-object -w --stdin)" | git mktree) &&
        for level in 1 2 3 4; do
            tree=$(for n in 0 1 2 3 4 5 6 7 8 9; do printf "040000 tree %s\td%s\n" "$tree" "$n"; done | git mktree)
        done &&
        git update-ref refs/heads/bomb "$(git '"${AGENT[*]}"' commit-tree "$tree" -p HEAD -m bomb)"'
    export SANDBOX_GIT_MAX_FILES=1000
    calls_before="$(wc -l <"$VM_CALLS")"
    sandbox_git fetch bomb
    expect "a git bomb is refused" 1 "too big to scan" "counted 1001 files" "sandbox/bomb didn't move"
    # Every git call before the size check's own ls-tree: none may list a tree's files
    listed="$(tail -n "+$((calls_before + 1))" "$VM_CALLS" | sed '/^git-ls-tree .*-r -l -z --full-tree/,$d' |
        grep -E '^git-(diff|diff-tree|ls-tree|ls-files|show|log|whatchanged|archive|grep|merge-tree|checkout|read-tree) ' || true)"
    [ -z "$listed" ] || bad "fetch listed a git bomb's files before its size check: $(head -n 3 <<<"$listed")"
    grep -q '^git-ls-tree .*-r -l -z --full-tree' "$VM_CALLS" || bad "the git-bomb check didn't see the size check's own git ls-tree"
    unset SANDBOX_GIT_MAX_FILES
    export SANDBOX_GIT_MAX_BYTES=9999
    sandbox_git fetch bomb
    expect "too many bytes are refused" 1 "too big to scan" "more than 1000000 files or 9999 bytes"
    unset SANDBOX_GIT_MAX_BYTES
    [ "$(host_git rev-parse refs/remotes/sandbox/bomb)" != "$(host_git rev-parse refs/sandbox-git/vm/bomb)" ] ||
        bad "fetch pointed sandbox/bomb at a git bomb"
    export SANDBOX_GIT_MAX_FILES=10000
    sandbox_git fetch bomb
    expect "a tree at the limit is scanned" 0 "Copied 10000 files"
    unset SANDBOX_GIT_MAX_FILES
    export SANDBOX_GIT_MAX_FILES=1e6
    sandbox_git fetch bomb
    expect "a limit that isn't a number is refused" 1 "must be whole numbers"
    unset SANDBOX_GIT_MAX_FILES
    in_vm 'git update-ref -d refs/heads/bomb'
    # The cap on files written from what the VM sends: a write past it fails, and a lower limit stays
    eval "$(sed -n '/^limit_file_size() {$/,/^}$/p' "$REPO_DIR/host/sandbox-git/vm-ssh.sh")"
    # limit_file_size reads VM_FILE_LIMIT_KB
    # shellcheck disable=SC2034
    (VM_FILE_LIMIT_KB=4; limit_file_size; head -c 8192 /dev/zero >"$T/big") 2>/dev/null &&
        bad "a write past the file-size cap succeeded"
    [ "$(wc -c <"$T/big" | tr -d ' ')" = 4096 ] || bad "the file-size cap let $(wc -c <"$T/big") bytes through"
    # shellcheck disable=SC2034
    [ "$(ulimit -f 2; VM_FILE_LIMIT_KB=4; limit_file_size; ulimit -f)" = 2 ] ||
        bad "the file-size cap raised a lower limit"
    rm -f "$T/big"

    # push, and what stops it
    host_git merge -q --ff-only "$(in_vm 'git rev-parse HEAD')" || bad "couldn't merge the agent's work"
    printf 'hi\n' >"$HOST_REPO/from-host.txt"
    host_git add from-host.txt
    host_git commit -q --no-verify -m "from the host"
    sandbox_git push
    expect "push" 0 "Pushed $BRANCH into the VM"
    in_vm 'test -f from-host.txt' || bad "push: the file isn't in the VM's checkout"
    in_vm "printf 'agent\n' >>from-host.txt"
    printf 'host\n' >>"$HOST_REPO/from-host.txt"
    host_git commit -q --no-verify -a -m "again"
    sandbox_git push
    expect "push won't overwrite the agent's uncommitted work" 1 "Couldn't push"
    in_vm 'git checkout -- from-host.txt'
    sandbox_git push
    expect "push once the VM's checkout is clean" 0 "Pushed $BRANCH into the VM"
    # push leaves sandbox/BRANCH alone, so diff doesn't blame plain git for it
    sandbox_git diff
    expect "diff after a push" 0 "as fetch scanned it"
    hidden "diff blamed plain git for a push" "has moved"

    # What remove won't lose
    in_vm "printf 'x\n' >new.txt"
    sandbox_git remove
    expect "remove keeps uncommitted work" 1 "uncommitted file(s)"
    in_vm 'git add new.txt && git '"${AGENT[*]}"' stash -q'
    sandbox_git remove
    expect "remove keeps stashes" 1 "stash(es)"
    in_vm 'git stash drop -q'
    # Too many files to list: it shows the first ten, and still says why it stopped. Long names, so
    # that the list is bigger than a pipe holds
    # shellcheck disable=SC2016  # the VM's shell expands these
    in_vm 'mkdir many && i=0 && while [ $i -lt 5000 ]; do : >"many/a-long-name-for-a-long-list-of-untracked-files-$i"; i=$((i + 1)); done'
    sandbox_git remove
    expect "remove with thousands of files in the VM" 1 "5000 uncommitted file(s)" "Nothing was removed"
    in_vm "rm -rf many"

    in_vm "git checkout -q --detach"
    agent_commits "on no branch"
    sandbox_git remove
    expect "remove keeps a detached HEAD's commits" 1 "detached HEAD has commits this host hasn't fetched" \
        "git switch -c NAME" "Nothing was removed"
    in_vm true || bad "remove refused, but the VM's copy is gone"
    in_vm "git checkout -q -"

    agent_commits "not fetched yet"
    sandbox_git remove
    expect "remove keeps commits this host hasn't fetched" 1 "hasn't fetched"
    sandbox_git remove --force
    expect "remove --force" 0 "Deleted"
    VM_COPY=false
    [ ! -e "$VM_HOME/development/$NAME" ] || bad "remove --force left the VM's copy"
    [ -z "$(host_git for-each-ref refs/sandbox-git/)" ] || bad "remove left refs under refs/sandbox-git/"
    # With the remote gone already, remove still deletes sandbox-git's refs
    host_git update-ref refs/sandbox-git/vm/left "$(host_git rev-parse HEAD)"
    sandbox_git remove
    expect "remove with no remote" 0 "no 'sandbox' remote" "Removed sandbox-git's 1 ref(s)"
    [ -z "$(host_git for-each-ref refs/sandbox-git/)" ] || bad "remove with no remote left refs under refs/sandbox-git/"

    # init leaves a folder that isn't its own alone
    name="fetch-test-taken"
    mkdir "$VM_HOME/development/$name"
    touch "$VM_HOME/development/$name/keep.txt"
    HOST_REPO="$T/$name"
    mkdir "$HOST_REPO"
    git -C "$HOST_REPO" init -q
    host_git commit -q --no-verify --allow-empty -m start
    sandbox_git "${TARGET[@]}" init
    expect "init leaves a folder with other files in it" 1 "isn't empty"
    [ -e "$VM_HOME/development/$name/keep.txt" ] || bad "init touched a folder that isn't its own"

    [ -f "$HOME/.config/sandbox-git/aliases.sh" ] || bad "init didn't write the shell commands to the test's home"
    [ ! -e "$REAL_HOME/development/$NAME" ] || bad "the test reached your real home"
}

# What the scanners find in files that haven't changed since the VM's branch left yours is shown
# apart, and alone it needs no attention: your branch has those files already, and a fetch with
# nothing new wouldn't scan them at all. A finding semgrep reports twice shows once, with its code.
unchanged_files() {
    local work text
    start_repo
    in_vm 'printf "same();\n" >same.js && printf "echo same\n" >same.sh'
    agent_commits "files that stay the same"
    rcs 0 0 0 0
    sandbox_git fetch
    host_git merge -q --ff-only "$(in_vm 'git rev-parse HEAD')" || bad "couldn't merge the scanned commit"
    in_vm 'printf "x\nnew();\n" >new.js && printf "echo new\n" >new.sh'
    agent_commits "files that change"

    export STUB_JSON='{"results": [
        {"path": "@TARGET@/tree/new.js", "check_id": "rule.new", "start": {"line": 2, "col": 1},
         "extra": {"severity": "WARNING", "message": "A new one."}},
        {"path": "@TARGET@/tree/new.js", "check_id": "rule.new", "start": {"line": 2, "col": 5},
         "extra": {"severity": "WARNING", "message": "A new one."}},
        {"path": "@TARGET@/tree/same.js", "check_id": "rule.same", "start": {"line": 1}, "extra": {"message": "An old one."}}],
      "errors": [
        {"type": "Internal matching error", "rule_id": "r.crash", "path": "@TARGET@/tree/new.js"},
        {"type": "Internal matching error", "rule_id": "r.crash", "path": "@TARGET@/tree/same.js"},
        {"type": "Internal matching error", "rule_id": "r.pro", "path": "@TARGET@/tree/new.js", "message":
         "Internal matching error when running r.pro on @TARGET@/tree/new.js:\n An error occurred while invoking the Semgrep engine. Please help us fix this by creating an issue at https://github.com/semgrep/semgrep\n\nmetavariable-name:module(s) operator is only supported in the Pro engine"}]}'
    rcs 0 0 1 1
    STUB_OUTPUT='files/tree/new.sh:1:1: warning: a new problem [SC1]\nfiles/tree/same.sh:1:1: note: an old problem [SC2]' \
        sandbox_git fetch
    expect "findings in changed and unchanged files" 2 "semgrep found something (full report:" \
        "new.js:2: rule.new (WARNING)" "2| new();" \
        "semgrep also found 1 thing(s) in files that haven't changed since sandbox/$BRANCH left $BRANCH." \
        "Some of semgrep's rules failed on these files" "r.crash (Internal matching error):" \
        "semgrep couldn't fully check 1 file(s) that haven't changed" \
        "These semgrep rules need its Pro engine, which fetch doesn't use, so they can't find anything:" "        r.pro" \
        "shellcheck found something" "a new problem" "shellcheck also found 1 thing(s) in files that haven't changed"
    hidden "a rule that needs semgrep's Pro engine was listed as a rule that failed on a file" "r.pro (Internal"
    for text in rule.same "an old problem" same.js; do
        hidden "something in an unchanged file was shown: $text" "$text"
    done
    [ "$(grep -c 'new.js:2: rule.new' "$T/out")" = 1 ] || bad "a finding semgrep reported twice was shown twice"
    work="$(sed -n 's/^ *Reports: //p' "$T/out" | tail -n 1)"
    for text in "same.js:1: rule.same" "an old problem" "      same.js"; do
        grep -qF -- "$text" "$work/unchanged.txt" 2>/dev/null || bad "unchanged.txt doesn't have: $text"
    done

    export STUB_JSON='{"results": [{"path": "@TARGET@/tree/same.js", "check_id": "rule.same", "start": {"line": 1}}], "errors": []}'
    STUB_OUTPUT='files/tree/same.sh:1:1: note: an old problem [SC2]' sandbox_git fetch
    expect "findings only in files that haven't changed" 0 "semgrep: nothing found in changed files." \
        "shellcheck: nothing found in changed files." "semgrep also found 1 thing(s)" "shellcheck also found 1 thing(s)"
    hidden "a finding only in an unchanged file needed attention" "found something"

    # Without a JSON report to read, semgrep's text report is shown as it is
    rcs 0 0 0 1
    STUB_JSON='not json' STUB_OUTPUT='a finding in the text report' sandbox_git fetch
    expect "a finding and a broken JSON report" 2 "semgrep found something" "a finding in the text report" \
        "Couldn't read semgrep's JSON report"
    unset STUB_JSON
    rcs 0 0 0 0
}

case "$MODE" in
  stubs)
    use_fake_vm
    stub_scanners "$T/bin" "$T/calls"
    for tool in sh bash sed grep awk mktemp rm tr cut head tail wc sort uniq dirname basename \
                mkdir rmdir chmod cat ls env find stat touch id tee mv cp tar fold; do
        ln -s "$(command -v "$tool")" "$T/bin/$tool"
    done
    # python3 logs each call with the file-size cap it ran under. (A variable names the stand-in, so
    # tests/test_inline_python.py doesn't take this shell script for Python.)
    stub="$T/bin/python3"
    cat >"$stub" <<STUB
#!/bin/sh
printf 'python3 %s FILE_LIMIT=%s\n' "\$*" "\$(ulimit -f)" >>"$T/python-calls"
exec "$(command -v python3)" "\$@"
STUB
    chmod +x "$stub"
    # git logs each call on this host, not in the fake VM: git-COMMAND, its arguments, and the
    # environment variable that matters
    cat >"$T/bin/git" <<STUB
#!/bin/sh
if [ "\$HOME" != "\$VM_HOME" ]; then
    cmd="" skip=false
    for arg in "\$@"; do
        if [ "\$skip" = true ]; then skip=false; continue; fi
        case "\$arg" in -c|-C) skip=true ;; -*) ;; *) cmd="\$arg"; break ;; esac
    done
    printf 'git-%s %s GIT_TERMINAL_PROMPT=%s\n' "\$cmd" "\$*" "\${GIT_TERMINAL_PROMPT-}" >>"\$VM_CALLS"
fi
exec "$(command -v git)" "\$@"
STUB
    chmod +x "$T/bin/git"
    TEST_PATH="$T/bin"
    workflow
    logic
    unchanged_files
    # Every call to the VM, and every git or less call that shows what it sent, had its settings
    flags="$(missing_flags "$VM_CALLS" "$VM_FLAGS")"
    [ -z "$flags" ] || bad "calls left out: $flags"
    # git's ssh calls and run_in_vm's (sh -s) were all checked, and all ran under the file-size cap
    for want in git-upload-pack git-receive-pack 'sh -s'; do
        grep " sb-agent@[^ ]* $want" "$VM_CALLS" >"$T/these" || bad "no ssh call ran $want, so its settings weren't checked"
        if grep -q ' FILE_LIMIT=unlimited$' "$T/these"; then bad "an ssh call that ran $want had no file-size cap"; fi
    done
    # So did the copies fetch makes for the scanners
    for want in /export.py '/renamed.py link'; do
        grep -F "$want " "$T/python-calls" >"$T/these" || bad "fetch never ran $want"
        if grep -q ' FILE_LIMIT=unlimited$' "$T/these"; then bad "fetch ran $want with no file-size cap"; fi
    done
    ;;
  *)
    missing=""
    for name in $SCANNERS; do
        command -v "$name" >/dev/null 2>&1 || missing="$missing $name"
    done
    if [ -n "$missing" ]; then
        echo "FAILED: not installed:$missing"
        echo "Install them: docs/vulnerability-scanning.md, \"Install the scanners\"."
        exit 1
    fi
    if [ "$MODE" = real ]; then use_fake_vm; else export XDG_CONFIG_HOME="$T/config"; fi
    TEST_PATH="$T/bin:$PATH"
    workflow
    ;;
esac

[ "$FAILED" -eq 0 ] || exit 1
case "$MODE" in
  stubs) echo "sandbox-git's workflow: ok" ;;
  real)
    echo
    echo "All four scanners are installed, and each caught its planted file through fetch."
    echo "Once you've created a VM, run: tests/test-fetch.sh --vm NAME"
    ;;
  vm)
    echo
    echo "fetch works with this VM: all four scanners caught what the agent committed there."
    ;;
esac
[ "$MODE" = stubs ] ||
    echo "That shows they work, not that a repo is safe: docs/vulnerability-scanning.md, \"What the scans can't catch\"."
