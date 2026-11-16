# shellcheck shell=bash
# --verify: runs verify-vm in a VM from the host, as sb-admin and as sb-agent. With --emulators,
# sb-agent's run also boots the Android emulators.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# Each account logs in with the host's SSH key, so it needs no password. Only sudo does, for the
# checks that need root. Everything the VM prints is untrusted: it's cleaned before it's shown.
# sb-agent's run gets no terminal and no input. verify-vm does the same for what sb-admin's run
# starts as sb-agent. So nothing typed here reaches code in that account.

# The line verify-vm prints once it has run every check
VERIFY_DONE_RE='^[0-9]+ passed, [0-9]+ failed, [0-9]+ warnings$'
VERIFY_ACCOUNTS=(sb-admin sb-agent)
# The most that's kept of what a login prints: it's normally nothing
VERIFY_LOGIN_LIMIT=65536
# sudo's permission lasts for this terminal, so verify-vm can use it. Without it, the checks that
# need root are skipped, and the others still run. Only sb-admin's run prints this line.
VERIFY_NO_SUDO="sudo didn't work, so the checks that need root are skipped."
VERIFY_ADMIN_COMMAND="sudo -v || echo \"$VERIFY_NO_SUDO\"; verify-vm"
# sudo can still stop working during the run. Then sb-admin's run skips each check that needs root
# with a line that says "needs root".
VERIFY_NEEDS_ROOT_RE='^  SKIP  .*needs root'

# verify_clean MODE [LOG]: cleans text from the VM (clean.py says how)
verify_clean() { python3 -I "$REPO_DIR/host/sandbox-git/clean.py" "$@"; }

# Succeeds if someone can type sb-admin's password here
verify_has_terminal() { [ -t 0 ] && [ -t 1 ]; }

# verify_login_check ACCOUNT ADDRESS: stops, saying why, unless ACCOUNT can log in with a key
verify_login_check() {
    local account="$1" addr="$2" out="$VERIFY_DIR/login" rc=0
    # Only the start is kept, but all of it is read: a reader that stopped early would make ssh fail
    # on a long output (a login message, or the account's .bashrc), as if the login had
    ssh "${SSH_OPTS[@]}" -T -n "$account@$addr" true 2>&1 |
        { head -c "$VERIFY_LOGIN_LIMIT"; cat >/dev/null; } >"$out" || rc=${PIPESTATUS[0]}
    if [ "$rc" -eq 0 ]; then
        return 0
    fi
    verify_clean strip-color <"$out" >"$out.clean"
    if grep -Eq 'Password change required|password has expired' "$out.clean"; then
        die "$account still has its first password. Log in as $account in the VM's window, choose a new one and let its setup finish, then run this again."
    fi
    if grep -q 'REMOTE HOST IDENTIFICATION HAS CHANGED' "$out.clean"; then
        die "The VM's SSH host key changed. That's expected after recreating a VM at the same address. If you did, run: ssh-keygen -R $addr"
    fi
    if grep -q 'Permission denied' "$out.clean"; then
        die "The VM didn't accept this host's SSH key for $account (setup.sh offers $SANDBOX_KEY and ~/.ssh/id_*)."
    fi
    cat "$out.clean" >&2
    die "Couldn't log in to the VM as $account at $addr."
}

# verify_run ACCOUNT ADDRESS: runs verify-vm as ACCOUNT, shows what it prints and saves it for the
# report. The report goes by what verify-vm printed, so ssh's exit status doesn't matter here. With
# a terminal, ssh's escape character is off: a password can start with ~.
verify_run() {
    local account="$1" addr="$2" log="$VERIFY_DIR/$1" command=verify-vm
    # --emulators is for sb-agent's run: sb-admin's run skips the Android checks
    if [ "$account" = sb-agent ] && [ "$VERIFY_EMULATORS" = true ]; then
        command="verify-vm --emulators"
    fi
    echo
    info "Running verify-vm as $account..."
    if [ "$account" = sb-admin ] && verify_has_terminal; then
        note "sudo asks for sb-admin's password, once, for the checks that need root."
        ssh "${SSH_OPTS[@]}" -o EscapeChar=none -tt "$account@$addr" "$VERIFY_ADMIN_COMMAND" 2>&1 \
            | verify_clean stream-raw "$log" || true
    else
        if [ "$account" = sb-admin ]; then
            warn "There's no terminal to type sb-admin's password in, so the checks that need root are skipped."
            VERIFY_ROOT_SKIPPED=true
        fi
        ssh "${SSH_OPTS[@]}" -T -n "$account@$addr" "$command" 2>&1 | verify_clean stream "$log" || true
    fi
}

# verify_report: prints each account's result, then what needs attention. Fails unless both runs
# finished, no check failed and the checks that need root ran: they say if the firewall is in force.
# Other skipped checks don't count: sb-admin always skips what's only for sb-agent.
verify_report() {
    local account log result skipped problems good=true
    echo
    info "Results:"
    for account in "${VERIFY_ACCOUNTS[@]}"; do
        log="$VERIFY_DIR/$account"
        result="$(grep -E "$VERIFY_DONE_RE" "$log" | tail -n 1)" || result=""
        skipped="$(grep -c '^  SKIP  ' "$log")" || skipped=0
        if [ -z "$result" ]; then
            warn "$account: verify-vm didn't finish (see above)"
            good=false
        elif [[ $result == *" 0 failed,"* ]]; then
            ok "$account: $result, $skipped skipped"
        else
            warn "$account: $result, $skipped skipped"
            good=false
        fi
    done
    if grep -qF "$VERIFY_NO_SUDO" "$VERIFY_DIR/sb-admin"; then
        VERIFY_ROOT_SKIPPED=true
    fi
    if grep -qE "$VERIFY_NEEDS_ROOT_RE" "$VERIFY_DIR/sb-admin"; then
        VERIFY_ROOT_SKIPPED=true
    fi
    if [ "$VERIFY_ROOT_SKIPPED" = true ]; then
        warn "sb-admin: the checks that need root didn't run, so this VM isn't fully checked"
        good=false
    fi
    problems="$(for account in "${VERIFY_ACCOUNTS[@]}"; do
        sed -n -E "s/^  (FAIL|WARN)  /$account \\1  /p" "$VERIFY_DIR/$account"
    done)"
    if [ -n "$problems" ]; then
        echo
        info "What needs attention:"
        printf '%s\n' "$problems" | sed 's/^/    /'
    fi
    [ "$good" = true ]
}

# --verify NAME [--emulators]
verify_flow() {
    local name="$VERIFY_NAME" addr other account wake re='^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
    command -v python3 >/dev/null || die "--verify needs python3, to clean what the VM prints."
    valid_name "$name" || die "'$name' isn't the name of a VM setup.sh makes ($(name_rules_text))."
    if ! backend_vm_exists "$name"; then
        if other="$(backend_similar_name "$name")"; then
            die "There's no VM named '$name' on this host, but there's '$other' (names must match exactly)."
        fi
        die "There's no VM named '$name' on this host (names are case-sensitive)."
    fi
    backend_vm_running "$name" || die "VM '$name' is shut off. Start it, wait for it to boot, then run this again."
    if wake="$(backend_vm_paused "$name")"; then
        die "VM '$name' is paused, so it can't answer. To go on: $wake. Then run this again."
    fi
    addr="$(backend_vm_address "$name")" || addr=""
    [[ $addr =~ $re ]] || die "Couldn't find the IPv4 address of VM '$name'. If it's still booting, wait a minute and try again."

    vm_ssh_options
    SSH_OPTS+=(-o LogLevel=ERROR -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)
    VERIFY_ROOT_SKIPPED=false
    info "Logging in to VM '$name' at $addr..."
    VERIFY_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sandbox-verify.XXXXXX")"
    CLEANUP_PATHS+=("$VERIFY_DIR")
    for account in "${VERIFY_ACCOUNTS[@]}"; do
        verify_login_check "$account" "$addr"
    done
    for account in "${VERIFY_ACCOUNTS[@]}"; do
        verify_run "$account" "$addr"
    done
    verify_report
}
