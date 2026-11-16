# shellcheck shell=bash
# What every call that talks to a VM, or shows what one sent, must pass, so that a hostile VM can't
# get git, ssh or less on this host to forward anything, run anything or skip a check. Sourced by
# the tests whose stand-ins log those calls.

# "CALL FLAG", a line each, for missing_flags (tests/lib.sh). CALL is ssh, less, or git-COMMAND for
# a git command. The stand-ins log the environment variables that matter as NAME=VALUE at the end.
# ssh: vm_ssh_options (host/names.sh). git: git_vm (host/sandbox-git/vm-ssh.sh) and the fetch and
# diff commands. less: page (host/sandbox-git/helpers.sh).
VM_FLAGS='ssh -o ForwardAgent=no
ssh -o ForwardX11=no
ssh -o ClearAllForwardings=yes
ssh -o ControlMaster=no
ssh -o ControlPath=none
ssh -o PermitLocalCommand=no
ssh -o RemoteCommand=none
ssh -o PasswordAuthentication=no
ssh -o KbdInteractiveAuthentication=no
ssh -o StrictHostKeyChecking=accept-new
ssh -o IdentitiesOnly=yes
git-fetch -c protocol.allow=never
git-fetch -c protocol.ssh.allow=always
git-fetch -c transfer.fsckObjects=true
git-fetch -c fetch.fsckObjects=true
git-fetch -c transfer.bundleURI=false
git-fetch -c submodule.recurse=false
git-fetch -c maintenance.auto=false
git-fetch -c gc.auto=0
git-fetch --no-tags
git-fetch --no-recurse-submodules
git-fetch --refmap=
git-fetch GIT_TERMINAL_PROMPT=0
git-push -c protocol.allow=never
git-push -c protocol.ssh.allow=always
git-push -c submodule.recurse=false
git-push -c push.recurseSubmodules=no
git-push -c push.followTags=false
git-push GIT_TERMINAL_PROMPT=0
git-log --no-pager
git-log -c log.showSignature=false
git-diff --no-pager
git-diff -c core.quotePath=true
git-diff --no-ext-diff
git-diff --no-textconv
less LESSSECURE=1
less LESSOPEN=
less LESSCLOSE=
less LESS=-FRX'
