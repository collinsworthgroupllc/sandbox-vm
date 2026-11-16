# shellcheck shell=bash
# --remove: removing a VM that setup.sh created.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# confirm_typed_name NAME: the user types NAME at the terminal to confirm deleting it; -y doesn't
# skip this
confirm_typed_name() {
    local name="$1" reply
    [ -t 0 ] || die "Deleting '$name' needs you to type its name at a terminal (-y doesn't skip this); nothing was deleted."
    printf "Type the VM's name to delete it and everything listed above: "
    IFS= read -r reply || reply=""
    [ "$reply" = "$name" ] || die "You typed '$reply', not '$name'; nothing was deleted."
}

# --remove NAME: deletes a VM setup.sh made, after listing what goes and having its name typed.
# Never stops a running VM. A VM setup.sh didn't make is refused first, before the running check,
# so nobody is told to shut down a VM that setup.sh then won't delete anyway.
remove_flow() {
    local name="$REMOVE_NAME" other
    valid_name "$name" || die "'$name' isn't the name of a VM setup.sh makes ($(name_rules_text))."
    if ! backend_vm_exists "$name"; then
        # A VM whose name differs only in case
        if other="$(backend_similar_name "$name")"; then
            die "There's no VM named '$name' on this host, but there's '$other' (names must match exactly, upper and lower case too): $(setup_cmd) --remove $other"
        fi
        die "There's no VM named '$name' on this host (names are case-sensitive)."
    fi
    backend_removal_check "$name"
    if backend_vm_running "$name"; then
        die "VM '$name' is running; shut it down first ($(backend_shutdown_hint "$name")), then run $(setup_cmd) --remove $name again."
    fi
    info "Removing VM '$name' deletes:"
    backend_removal_list "$name"
    if [ "$DRY_RUN" = true ]; then
        ok "Dry run: nothing was deleted. Without --dry-run, you'd type the VM's name to confirm."
        return 0
    fi
    confirm_typed_name "$name"
    backend_remove_vm "$name"
    ok "VM '$name' removed."
}
