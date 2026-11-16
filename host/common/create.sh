# shellcheck shell=bash
# Creating the VM, the dry run, and the next steps shown at the end.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# full_path PATH: PATH from the folder setup.sh was run in, as a full path (~ expanded)
full_path() {
    local path
    path="$(expand_home "$1")"
    case "$path" in
      /*) printf '%s' "$path" ;;
      *) printf '%s/%s' "$PWD" "${path#./}" ;;
    esac
}

# recreate_cmd: the command that makes this VM again, ready to paste in any folder: setup.sh by its
# full path with the options it was run with (but -y, and --config and --storage as full paths),
# and -n NAME when the VM got the default name, so it gets the same one
recreate_cmd() {
    local cmd arg path_next=false
    cmd="$(full_setup_cmd)"
    [ -n "$OPT_NAME" ] || cmd="$cmd -n $VM_NAME"
    for arg in ${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}; do
        if [ "$path_next" = true ]; then
            cmd="$cmd $(shown_path "$(full_path "$arg")")"
            path_next=false
            continue
        fi
        case "$arg" in
          -y|--yes) continue ;;
          --config|--storage) path_next=true ;;
          --config=*|--storage=*)
            cmd="$cmd ${arg%%=*}=$(shown_path "$(full_path "${arg#*=}")")"
            continue ;;
        esac
        cmd="$cmd $(shell_quote "$arg")"
    done
    printf '%s\n' "$cmd"
}

# step N TEXT: one numbered next step, wrapped
step() {
    local prefix="$1. " line
    while IFS= read -r line; do
        note "$prefix$line"
        prefix="   "
    done <<EOF
$(printf '%s\n' "$2" | fold -s -w 88 | sed 's/ *$//')
EOF
}

# step_command COMMAND: a command under a step, on a line of its own (not wrapped, so it pastes)
step_command() { note "     $1"; }

next_steps() {
    local tool title user_tools="" apps="" ssh_key="" sandbox_git key default_key=false
    for tool in ${TOOLS_CHOSEN[@]+"${TOOLS_CHOSEN[@]}"}; do
        if title="$(user_tool_title "$tool")"; then user_tools="$user_tools, $title"; fi
        if title="$(app_tool_title "$tool")"; then apps="${apps:+$apps, }$title"; fi
    done
    [ -z "$apps" ] || apps=" The VM's install puts in $apps, for sb-agent only; if one is missing (its download failed), as sb-admin run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh."
    # A plain ssh offers only its default keys (and what ssh-agent holds): when no installed key has
    # one of those names, step 4 names the first, by its private key (or its .pub, for a key in
    # ssh-agent only)
    for key in ${SSH_PUBKEYS[@]+"${SSH_PUBKEYS[@]}"}; do
        case "$key" in
          "$HOME"/.ssh/id_rsa.pub|"$HOME"/.ssh/id_ecdsa.pub|"$HOME"/.ssh/id_ecdsa_sk.pub|"$HOME"/.ssh/id_ed25519.pub|"$HOME"/.ssh/id_ed25519_sk.pub)
            default_key=true ;;
        esac
    done
    if [ "$default_key" = false ] && [ "${#SSH_PUBKEYS[@]}" -gt 0 ]; then
        key="${SSH_PUBKEYS[0]%.pub}"
        [ -f "$key" ] || key="${SSH_PUBKEYS[0]}"
        ssh_key="-i $(shown_path "$key") "
    fi
    echo
    ok "═════════════════════════════════════════════════════════════════════"
    if [ -n "${VM_START_PROBLEM:-}" ]; then
        warn "VM '$VM_NAME' is created, but setup.sh couldn't start it: $VM_START_PROBLEM"
        info "Once it's running:"
    elif [ "$HOST_KIND" = linux ]; then
        ok "VM '$VM_NAME' is installed and starting."
    else
        ok "VM '$VM_NAME' is running in UTM."
    fi
    backend_next_steps
    echo
    info "Then, in this order:"
    step 1 "Log in as sb-admin with password changeme, and choose a strong new password you use nowhere else: it's the sudo password. A notice explains sb-agent's firewall (agent-net), and a terminal opens, installs Google Chrome and removes Thunderbird (it asks for sb-admin's new password, for sudo)."
    local agent_step="Log out, log in as sb-agent with password changeme, and choose a different password: a simple one is fine, but never sb-admin's."
    agent_step="$agent_step A terminal opens and installs sb-agent's own tools (nvm + Node.js, Podman$user_tools).$apps"
    step 2 "$agent_step Run AI agents and AI apps only as sb-agent: sb-admin has sudo, and the firewall doesn't apply to it."
    step 3 "Check the VM: once both accounts' setups have finished, run the --verify command at the end of this output, on this host. It logs in with your SSH key and runs verify-vm as each account. It asks for sb-admin's password once, for the checks that need root."
    step 4 "SSH (keys only): ssh ${ssh_key}sb-agent@<VM address>. Change each account's password first, at the desktop or with a plain ssh login like that one: until then git sync and scp fail with \"Password change required but no TTY available\"."
    # Run in the user's own repo, not this one, so always by its full path
    sandbox_git="$(shown_path "$REPO_DIR/sandbox-git")"
    step 5 "Git: cd into your project's repo on this host and run the first command below, once; the other two then push your commits into the VM and fetch the agent's back for review. The VM never needs your GitHub credentials."
    step_command "$sandbox_git --vm $VM_NAME init"
    step_command "$sandbox_git push"
    step_command "$sandbox_git fetch"
    step 6 "Recreate the VM now and then, so nothing an agent left behind stays:"
    step_command "$(full_setup_cmd) --remove $VM_NAME"
    step_command "$(recreate_cmd)"
    if [ "$CLIPBOARD" = true ]; then
        echo
        warn "The clipboard is shared with this host: code in the VM can read what you copy here and put text on your clipboard." \
            "If you'll copy anything sensitive here (passwords, tokens, keys), turn sharing off first: docs/network.md, \"Turn it off or on\"." \
            "Check what you paste from the VM, above all into a host terminal."
    fi
    if [ "$SOUND" = true ]; then
        echo
        warn "Sound is on. $(mic_risk)" \
            "Mute the microphone when you're not talking to an AI app: docs/network.md, \"Sound and the microphone\"."
    fi
    if [ -n "${VPN_IF:-}" ]; then
        echo
        warn "$(vpn_warning)"
    fi
    if [ -n "${ROUTER_V6:-}" ]; then
        echo
        warn "$(router_v6_warning)"
    fi
    # Last, so they're at the bottom of the terminal: how to follow the install, if it's still to
    # come (a Mac), then how to check the VM once it's done
    backend_last_steps
    echo
    important "Check the VM once both accounts' first logins have finished (steps 1 and 2). In any terminal on this host:"
    show_command "$(full_setup_cmd) --verify $VM_NAME"
}

# The last checks come first, so nothing on this host changes until they pass: Ubuntu's signature on
# SHA256SUMS, then the SSH key, which the seed needs
create_vm() {
    check_xubuntu_arm64_iso
    verify_release_sums
    ensure_ssh_key
    render_seed
    # Set by the backend when the VM is made but didn't start: the next steps still matter then
    # (how to finish the install, the first logins), and setup.sh still fails
    VM_START_PROBLEM=""
    backend_create_vm
    next_steps
    [ -z "$VM_START_PROBLEM" ] || exit 1
}

# Dry run: the checks a real run makes before it changes anything (this host, and that what it will
# download is there and signed), plus rendering and checking the seed, in a temporary folder. Only
# small files are downloaded (SHA256SUMS and its signature); nothing is installed or changed, and
# sudo is never run. It can't show that the install itself will work: only installing shows that.
# The temporary folder goes when setup.sh exits, with the rest of CLEANUP_PATHS.
dry_run() {
    check_xubuntu_arm64_iso
    check_ssh_keygen
    verify_release_sums
    echo
    info "Dry run: checking the seed..."
    render_seed
    if [ "$SSH_KEY_NEEDED" = true ]; then
        note "A real run creates the SSH key $SANDBOX_KEY first (ssh-keygen -t ed25519 -N '')."
    fi
    backend_dry_run_report
    ok "Dry run finished: nothing was changed. Run without --dry-run to create the VM."
}
