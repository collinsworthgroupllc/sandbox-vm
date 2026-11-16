#!/bin/bash
# ./setup.sh --verify NAME: logs in as each account with a key, keeps what the VM prints from
# controlling this terminal, and reports honestly when a check failed or never ran.
#
# Nothing logs in to a VM: ssh and the backend are shell functions here. The cleaning is the real
# clean.py. Each run is a new bash under set -euo pipefail, as in setup.sh, so a mistake with an
# exit status stops it here as it would there.

# verify.sh, which ShellCheck doesn't follow here, reads these settings
# shellcheck disable=SC2034

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/vm-flags.sh
. "$REPO_DIR/tests/vm-flags.sh"
export REPO_DIR T HOME="$T/home" TMPDIR="$T"
mkdir -p "$HOME/.ssh"

cat >"$T/run.sh" <<'RUN'
set -euo pipefail
# shellcheck source=host/names.sh
. "$REPO_DIR/host/names.sh"
# shellcheck source=host/common/verify.sh
. "$REPO_DIR/host/common/verify.sh"

info() { echo "$*"; }
ok() { echo "OK $*"; }
warn() { echo "WARN $*"; }
note() { echo "$*"; }
die() { echo "DIED $*"; exit 1; }
valid_name() { [[ "$1" =~ $NAME_RE ]]; }
name_rules_text() { echo rules; }
backend_vm_exists() { [ "$1" = testvm ]; }
backend_similar_name() { return 1; }
backend_vm_running() { [ "$RUNNING" = yes ]; }
backend_vm_paused() { [ "${PAUSED:-no}" = yes ] && echo "resume it in UTM"; }
backend_vm_address() { echo "$ADDRESS"; }
verify_has_terminal() { [ "$TERMINAL" = yes ]; }

# Exits as the real one does: 1 for a failed check, 255 for a lost connection
ssh_status() {
    case "$1" in
        *" 0 failed,"*) return 0 ;;
        *" failed,"*) return 1 ;;
        *) return 255 ;;
    esac
}

# Records each call. A login check (the command true) fails with $LOGIN_ERROR for $LOGIN_FAILS.
# verify-vm prints $ADMIN_PRINTS or $AGENT_PRINTS; sb-admin's comes from a terminal, so its lines
# end in CRLF.
ssh() {
    local arg target="" command=""
    printf 'ssh %s\n' "$*" >>"$T/calls"
    for arg in "$@"; do
        if [ -n "$target" ]; then command="$arg"; fi
        case "$arg" in sb-*@*) target="$arg" ;; esac
    done
    if [ "$command" = true ]; then
        case "$target" in
            "$LOGIN_FAILS"@*) echo "$LOGIN_ERROR" >&2; return 255 ;;
        esac
        # A long login message: writing it fails once the reader has stopped
        if [ "${LOGIN_LONG:-no}" = yes ]; then
            head -c 300000 /dev/zero | tr '\0' x || return 255
        fi
        return 0
    fi
    case "$target" in
        sb-admin@*)
            printf '%b\n' "$ADMIN_PRINTS" | awk '{ printf "%s\r\n", $0 }'
            ssh_status "$ADMIN_PRINTS" ;;
        sb-agent@*)
            printf '%b\n' "$AGENT_PRINTS"
            ssh_status "$AGENT_PRINTS" ;;
    esac
}

CLEANUP_PATHS=()
verify_flow
RUN

run_flow() {
    : >"$T/calls"
    RC=0
    OUT="$("$BASH" "$T/run.sh" 2>&1)" || RC=$?
}
defaults() {
    export VERIFY_NAME=testvm VERIFY_EMULATORS=false RUNNING=yes PAUSED=no ADDRESS=192.168.122.9 TERMINAL=yes LOGIN_FAILS=nobody LOGIN_ERROR=""
    export ADMIN_PRINTS='  \033[32mPASS\033[0m  a check\n\n\033[1m12 passed, 0 failed, 0 warnings\033[0m'
    export AGENT_PRINTS='  PASS  a check\n  SKIP  a skipped check\n20 passed, 0 failed, 0 warnings'
}
has() { case "$OUT" in *"$1"*) ;; *) bad "$2: no '$1' in: $OUT" ;; esac; }
lacks() { case "$OUT" in *"$1"*) bad "$2: '$1' in: $OUT" ;; esac; }

# --- Everything passes ---
defaults; run_flow
[ "$RC" -eq 0 ] || bad "a clean run must exit 0, not $RC: $OUT"
has "OK sb-admin: 12 passed, 0 failed, 0 warnings, 0 skipped" "sb-admin's result"
has "OK sb-agent: 20 passed, 0 failed, 0 warnings, 1 skipped" "sb-agent's result"
lacks "What needs attention" "a clean run"

# --- How it logs in ---
CALLS="$(cat "$T/calls")"
flags="$(missing_flags "$T/calls" "$(grep '^ssh ' <<<"$VM_FLAGS")")"
[ -z "$flags" ] || bad "ssh calls left out: $flags"
if grep -Eq ' -[AXY]( |$)' "$T/calls"; then bad "ssh must never forward: $CALLS"; fi
grep -q -- 'EscapeChar=none -tt .*sb-admin@192.168.122.9 sudo -v' "$T/calls" \
    || bad "sb-admin needs a terminal for sudo, with no ssh escape character"
grep -q -- '-T -n .*sb-agent@192.168.122.9 verify-vm' "$T/calls" \
    || bad "sb-agent's run must get no terminal and no input"
if grep -q -- '-tt .*sb-agent@' "$T/calls"; then bad "sb-agent must never get a terminal"; fi
if grep -q -- '--emulators' "$T/calls"; then bad "without --emulators, no emulator may boot: $CALLS"; fi

# --- --emulators: only sb-agent's run gets it. sb-admin's run skips the Android checks. ---
for terminal in yes no; do
    defaults; export VERIFY_EMULATORS=true TERMINAL="$terminal"; run_flow
    grep -q -- '-T -n .*sb-agent@192.168.122.9 verify-vm --emulators$' "$T/calls" \
        || bad "--emulators must reach sb-agent's verify-vm: $(cat "$T/calls")"
    if grep -q -- 'sb-admin@.*--emulators' "$T/calls"; then
        bad "--emulators is for sb-agent's run only (terminal: $terminal): $(cat "$T/calls")"
    fi
done

# --- The checks that need root didn't run ---
defaults; TERMINAL=no; run_flow
[ "$RC" -ne 0 ] || bad "no terminal: the VM isn't fully checked, so it can't exit 0"
has "the checks that need root didn't run" "no terminal"
if grep -q -- '-tt' "$T/calls"; then bad "no terminal: nothing may ask for a password"; fi

defaults
export ADMIN_PRINTS="sudo didn't work, so the checks that need root are skipped."'\n  SKIP  rules\n5 passed, 0 failed, 0 warnings'
run_flow
[ "$RC" -ne 0 ] || bad "a failed sudo: the VM isn't fully checked, so it can't exit 0"
has "the checks that need root didn't run" "a failed sudo"
has "OK sb-agent" "a failed sudo must still run sb-agent's checks"

# sudo -v worked, but sudo stopped working during the run (timestamp_timeout=0, or sudo -K): no marker,
# only the checks' own SKIP lines
defaults
export ADMIN_PRINTS="  SKIP  whether the firewall's rules are in force (needs root: run sudo -v, then this again)"'\n5 passed, 0 failed, 0 warnings'
run_flow
[ "$RC" -ne 0 ] || bad "a check that needs root was skipped: the VM isn't fully checked, so it can't exit 0"
has "the checks that need root didn't run" "a root check skipped during the run"
# Every SKIP line verify-vm prints for that, as sb-admin, says "needs root"
skips="$(grep -E 'skip ".*sudo -v' "$REPO_DIR/vm/verify-vm.sh" | grep -v 'needs root: run sudo -v, then this again')"
[ -z "$skips" ] || bad "verify-vm skips a check that needs root without saying \"needs root\": $skips"

# --- Failures are reported ---
defaults; export AGENT_PRINTS='  FAIL  the firewall is off\n  WARN  a warning\n3 passed, 1 failed, 1 warnings'; run_flow
[ "$RC" -ne 0 ] || bad "a failed check must fail --verify"
has "WARN sb-agent: 3 passed, 1 failed, 1 warnings" "a failed check"
has "sb-agent FAIL  the firewall is off" "the attention list"
has "sb-agent WARN  a warning" "the attention list"

defaults; export ADMIN_PRINTS='  FAIL  a root check\n1 passed, 1 failed, 0 warnings'; run_flow
[ "$RC" -ne 0 ] || bad "sb-admin's failed check must fail --verify"
has "OK sb-agent" "sb-admin's failed check must still run sb-agent's checks"
has "sb-admin FAIL  a root check" "sb-admin's line in the attention list"

defaults; export ADMIN_PRINTS='  PASS  a check\nConnection lost'; run_flow
[ "$RC" -ne 0 ] || bad "a run that stopped early must fail --verify"
has "sb-admin: verify-vm didn't finish" "a run that stopped early"

# --- What the VM prints can't control this terminal ---
defaults; export AGENT_PRINTS='\033]0;evil title\007  PASS  a\033[2Jb\n1 passed, 0 failed, 0 warnings'; run_flow
case "$OUT" in *$'\033'*|*$'\007'*) bad "control characters from the VM reached the terminal" ;; esac
has "OK sb-agent: 1 passed" "cleaned output"

# --- Why it can't start ---
expect_stop() {
    run_flow
    [ "$RC" -ne 0 ] || bad "$2: must stop"
    has "$1" "$2"
    if grep -q 'verify-vm' "$T/calls"; then bad "$2: verify-vm must not run"; fi
}
defaults; export VERIFY_NAME=other; expect_stop "no VM named 'other'" "an unknown VM"
defaults; export VERIFY_NAME='-oProxyCommand=x'; expect_stop "isn't the name of a VM" "a name like an option"
defaults; export RUNNING=no; expect_stop "is shut off" "a VM that's off"
defaults; export PAUSED=yes; expect_stop "is paused, so it can't answer. To go on: resume it in UTM" "a paused VM"
defaults; export ADDRESS='-oProxyCommand=evil'; expect_stop "IPv4 address" "an address from the VM that isn't one"
defaults; export LOGIN_LONG=yes
run_flow
[ "$RC" -eq 0 ] || bad "a long login message: verify stopped: $OUT"
lacks "Couldn't log in" "a long login message"
export LOGIN_LONG=no
defaults; export LOGIN_FAILS=sb-agent LOGIN_ERROR='Password change required but no TTY available'
expect_stop "sb-agent still has its first password" "a password not changed yet"
defaults; export LOGIN_FAILS=sb-admin LOGIN_ERROR='@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @'
expect_stop "ssh-keygen -R 192.168.122.9" "a recreated VM"
defaults; export LOGIN_FAILS=sb-admin LOGIN_ERROR='sb-admin@x: Permission denied (publickey).'
expect_stop "didn't accept this host's SSH key" "a key the VM doesn't have"

# --- setup.sh's command line: these stop before anything else happens ---
# Only its option checks run, in a child shell with setup.sh's libraries loaded. setup.sh itself
# isn't run: if a check broke, it would start a remove or a verify on this computer.
# option_check ARGS...: prints what the option checks say, and VERIFY_EMULATORS if they pass
option_check() {
    local args=("$@")
    set --
    (
        # shellcheck source=/dev/null
        . "$REPO_DIR/host/common.sh"
        SETUP_CMD=./setup.sh
        HOST_KIND=linux
        # shellcheck disable=SC2329  # the libraries call it
        die() { echo "die: $*"; exit 3; }
        { parse_command_line "${args[@]}" && check_option_combinations \
            && echo "VERIFY_EMULATORS=$VERIFY_EMULATORS"; } 2>&1
    )
}
for args in "--verify x --cpus 2" "--verify x --dry-run" "--verify x --remove y" \
    "--verify x --emulators --cpus 2"; do
    # shellcheck disable=SC2086  # the words are separate arguments
    out="$(option_check $args)" && bad "setup.sh $args must refuse"
    case "$out" in *"--verify NAME works on its own"*) ;; *) bad "setup.sh $args: $out" ;; esac
done
# --emulators is only for --verify, so a create or a remove refuses it
for args in "--emulators" "-n x --cpus 2 --emulators" "--remove y --emulators"; do
    # shellcheck disable=SC2086  # the words are separate arguments
    out="$(option_check $args)" && bad "setup.sh $args must refuse"
    case "$out" in *"--emulators is for --verify NAME"*) ;; *) bad "setup.sh $args: $out" ;; esac
done
for args in "--verify x --emulators" "--emulators --verify x"; do
    # shellcheck disable=SC2086  # the words are separate arguments
    out="$(option_check $args)" || bad "setup.sh $args must work: $out"
    [ "$out" = VERIFY_EMULATORS=true ] || bad "setup.sh $args: $out"
done
# shellcheck disable=SC2086  # the words are separate arguments
out="$(option_check --verify x)" || bad "setup.sh --verify x must work: $out"
[ "$out" = VERIFY_EMULATORS=false ] || bad "setup.sh --verify x: $out"

[ "$FAILED" -eq 0 ] && echo "verify from the host: ok"
exit "$FAILED"
