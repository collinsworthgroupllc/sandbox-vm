# shellcheck shell=bash
# Talking to the VM: SSH, git and scripts run in the VM, explaining failures, pushing a branch.
# Part of sandbox-git, which sources it.

# SSH settings for every connection to the VM (vm_ssh_options, in host/names.sh), with no terminal.
setup_ssh() {
    local o
    vm_ssh_options
    SSH_OPTS+=(-o RequestTTY=no)
    GIT_SSH_CMD=ssh
    for o in "${SSH_OPTS[@]}"; do
        GIT_SSH_CMD="$GIT_SSH_CMD $(sq "$o")"
    done
}

# The most a file written from what the VM sends may hold, in KB: git's pack and output, and ssh's
# output, and fetch's copies for the scanners (export.py, renamed.py). Without it, one file from a
# hostile VM could fill this host's disk. A file past it stops git or ssh, and export.py flags it as
# not scanned.
VM_FILE_LIMIT_KB=4194304

# Sets that limit for this shell (run it in a subshell), unless a lower one is already set. A write
# past it then fails with "File too large", rather than killing the program and leaving a core dump.
limit_file_size() {
    local now
    trap '' XFSZ
    now="$(ulimit -f)"
    if [ "$now" = unlimited ] || [ "$now" -gt "$VM_FILE_LIMIT_KB" ]; then
        ulimit -f "$VM_FILE_LIMIT_KB"
    fi
}

# Runs git against the VM with the SSH settings above and with settings that treat what the VM sends
# as untrusted: ssh only, every received object checked, no bundle URIs, no submodules, no tags.
# git's output (which includes "remote:" lines written by the VM) is saved, then shown cleaned.
# No auto maintenance or gc: git fetch would start them under the limit above, so in a repo with
# packs over 4 GB the repack would fail and leave a tmp_pack file of up to 4 GB in .git. Your own
# git commands still run them.
git_vm() {
    local rc=0
    (
        limit_file_size
        GIT_SSH_COMMAND="$GIT_SSH_CMD" GIT_SSH_VARIANT=ssh GIT_TERMINAL_PROMPT=0 \
            git -c protocol.allow=never -c protocol.ssh.allow=always \
                -c transfer.fsckObjects=true -c fetch.fsckObjects=true -c transfer.bundleURI=false \
                -c submodule.recurse=false -c push.recurseSubmodules=no -c push.followTags=false \
                -c maintenance.auto=false -c gc.auto=0 \
                "$@" >"$WORK/git.out" 2>&1
    ) || rc=$?
    clean <"$WORK/git.out" | indent
    return "$rc"
}

# Runs the POSIX sh script on stdin in the VM as sb-agent. Its output is saved to $WORK/ssh.out and
# shown cleaned only on failure; the caller reads the cleaned stdout from $WORK/ssh.stdout.
run_in_vm() {
    local rc=0
    (
        limit_file_size
        ssh "${SSH_OPTS[@]}" -T "$VM_USER@$ADDR" 'sh -s' >"$WORK/ssh.raw" 2>"$WORK/ssh.out"
    ) || rc=$?
    clean <"$WORK/ssh.raw" >"$WORK/ssh.stdout"
    if [ "$rc" -ne 0 ]; then
        clean <"$WORK/ssh.out" | indent >&2
    fi
    return "$rc"
}

# Prints hints for the usual reasons a connection or push fails, from git's or ssh's output in $1.
explain_failure() {
    local f="$1" branch="${2:-the branch}" login=ssh
    # The key setup_ssh just logged in with: plain ssh doesn't offer setup.sh's key by itself.
    [ ! -f "$SANDBOX_KEY" ] || login="ssh -i ~/.ssh/sandbox-vm_ed25519"
    if grep -q 'REMOTE HOST IDENTIFICATION HAS CHANGED' "$f"; then
        note "The VM's SSH host key changed. That's expected after recreating the VM at the same address; if you did, forget the old key with: ssh-keygen -R $ADDR"
    fi
    if grep -Eq 'Password change required|password has expired' "$f"; then
        note "$VM_USER's password in the VM has expired: setup.sh makes each account choose its own at its first login, and until then SSH can't run git. Log in once as $VM_USER, at the VM's desktop or with: $login $VM_USER@$ADDR (it asks for the current password, changeme, then a new one twice). Then run this again."
    fi
    if grep -q 'Permission denied (publickey' "$f"; then
        note "The VM didn't accept this host's SSH key for $VM_USER. sandbox-git offers only ~/.ssh/id_* keys, ~/.ssh/sandbox-vm_ed25519 (setup.sh installs these) and any IdentityFile your ~/.ssh/config sets for the VM. Add yours to /home/$VM_USER/.ssh/authorized_keys in the VM."
    fi
    if grep -Eq 'Connection refused|timed out|No route to host|Could not resolve hostname|Network is unreachable' "$f"; then
        note "Couldn't reach $ADDR. Is the VM running and booted? --vm NAME looks up its current address."
    fi
    if grep -Eq 'fetch first|non-fast-forward' "$f"; then
        note "The VM's $branch has commits you haven't merged. Run sandbox-git fetch $(shq "$branch"), review, merge, then push again."
    fi
    if grep -Eq 'unstaged changes|staged changes|would be overwritten|Untracked working tree' "$f"; then
        note "The agent has uncommitted changes in the VM's checkout of $branch. Commit or stash them in the VM, then push again."
    fi
    if grep -Eq 'fsck error|index-pack failed|hasDotgit|badTree|zeroPaddedFilemode' "$f"; then
        note "git refused objects from the VM because they're malformed. Normal work doesn't produce these: treat the VM as compromised, and recreate it."
    fi
    if grep -Eq 'does not appear to be a git repository|not a git repository' "$f"; then
        note "The VM's folder isn't a git repo (any more). Recreate it with: sandbox-git init"
    fi
}

# Pushes local branch $1 into the VM, refusing to overwrite work there.
push_branch() {
    local branch="$1"
    git rev-parse -q --verify "refs/heads/$branch^{commit}" >/dev/null ||
        die "There's no branch '$branch' in this repo."
    info "Pushing $branch into the VM ($VM_USER@$ADDR, $(url_path_to_dir "$URL_PATH"))..."
    # By its URL, not the remote's name, so git leaves sandbox/BRANCH alone: only fetch (and plain
    # git) moves it, and diff can tell when plain git did
    if ! git_vm push "$(git config --get "remote.$REMOTE.url")" "refs/heads/$branch:refs/heads/$branch"; then
        explain_failure "$WORK/git.out" "$branch"
        die "Couldn't push $branch into the VM."
    fi
    ok "Pushed $branch into the VM. If it's the branch checked out there, its files were updated too."
}

# The script init runs in the VM as sb-agent: creates the repo folder, sets it up to receive pushes
# into its checked-out branch, and checks out BRANCH while it has no commits. Prints DIR=<folder>.
# If sb-agent has no global git identity yet, gives it NAME and EMAIL (yours on this host) and
# prints IDENTITY_SET, or prints NO_IDENTITY when they're empty. One that's set is never changed.
vm_init_script() {
    printf 'dir=%s\nbranch=%s\nname=%s\nemail=%s\n' "$(sq "$1")" "$(sq "$2")" "$(sq "$3")" "$(sq "$4")"
    cat <<'SH'
set -eu
case $dir in
  "~/"*) dir=$HOME/${dir#"~/"} ;;
esac
if ! command -v git >/dev/null 2>&1; then
    echo "git isn't installed in the VM. As sb-admin there: sudo apt install git" >&2
    exit 3
fi
if [ -e "$dir" ] && [ ! -d "$dir" ]; then
    echo "$dir exists in the VM and isn't a folder. Pick another one: sandbox-git init DIR" >&2
    exit 3
fi
if [ -d "$dir" ] && [ ! -e "$dir/.git" ] && [ -n "$(ls -A "$dir")" ]; then
    echo "$dir already exists in the VM, isn't empty and isn't a git repo. Pick another folder: sandbox-git init DIR" >&2
    exit 3
fi
mkdir -p "$dir"
cd "$dir"
[ -e .git ] || git init -q
# A push to the checked-out branch also updates its files, unless the agent has uncommitted changes.
git config receive.denyCurrentBranch updateInstead
# Accept pushes from a shallow clone (git clone --depth N) on the host.
git config receive.shallowUpdate true
if ! git rev-parse -q --verify HEAD >/dev/null; then
    git symbolic-ref HEAD "refs/heads/$branch"
fi
echo "DIR=$PWD"
if ! git config --global user.name >/dev/null || ! git config --global user.email >/dev/null; then
    if [ -n "$name" ] && [ -n "$email" ]; then
        git config --global user.name >/dev/null || git config --global user.name "$name"
        git config --global user.email >/dev/null || git config --global user.email "$email"
        echo IDENTITY_SET
    else
        echo NO_IDENTITY
    fi
fi
SH
}

# The script remove runs in the VM as sb-agent on the repo at DIR. Prints GONE if there's no DIR, and
# NOT_REPO if DIR is a symbolic link, isn't a git repo or is sb-agent's home: those are never
# deleted. Otherwise, check prints what deleting it would lose: a DIRTY line per uncommitted file, a
# STASH line per stash and a BRANCH line with each branch's commit (this host looks for those); and
# delete deletes DIR and prints REMOVED.
vm_remove_script() {
    printf 'dir=%s\nmode=%s\n' "$(sq "$1")" "$2"
    cat <<'SH'
set -u
case $dir in
  "~/"*) dir=$HOME/${dir#"~/"} ;;
esac
if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
    echo GONE
    exit 0
fi
if [ -L "$dir" ] || [ ! -d "$dir/.git" ] || [ "$(cd "$dir" && pwd -P)" = "$(cd && pwd -P)" ]; then
    echo NOT_REPO
    exit 0
fi
if [ "$mode" = delete ]; then
    rm -rf -- "$dir" && echo REMOVED
    exit
fi
cd "$dir" || exit 3
status=$(git status --porcelain --untracked-files=all) || status="?? (git status failed)"
[ -z "$status" ] || printf '%s\n' "$status" | sed 's/^/DIRTY /'
git stash list | sed 's/^/STASH /'
git for-each-ref --format='BRANCH %(objectname) %(refname:strip=2)' refs/heads/
# A detached HEAD's commits are on no branch
if ! git symbolic-ref -q HEAD >/dev/null; then
    head=$(git rev-parse -q --verify HEAD) && echo "DETACHED $head"
fi
SH
}
