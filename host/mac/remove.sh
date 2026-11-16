# shellcheck shell=bash
# Removing a VM: the checks, what goes, and the removal.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

# Why --remove mustn't delete the VM named $1, in MAC_RM_REFUSAL: missing,
# several (MAC_RM_COUNT VMs of that name), shared (its UUID MAC_RM_UUID is
# another one's too), outside (not in UTM's folder), untagged (setup.sh didn't
# make it) or running (MAC_RM_STATUS isn't stopped); empty when it may, and
# then MAC_REMOVE_UUID and MAC_REMOVE_BUNDLE are set for the next steps. Only
# looks.
mac_removal_refusal() {
    local name="$1" entries count row folder tagged uuid status
    MAC_RM_REFUSAL=""; MAC_RM_COUNT=0; MAC_RM_UUID=""; MAC_RM_STATUS=""
    mac_utm_list_or_die
    entries="$(mac_utm_entries "$name")"
    count=0
    [ -z "$entries" ] || count="$(printf '%s\n' "$entries" | wc -l | tr -d ' ')"
    MAC_RM_COUNT=$count
    if (( count == 0 )); then MAC_RM_REFUSAL=missing; return 0; fi
    if (( count > 1 )); then MAC_RM_REFUSAL=several; return 0; fi
    IFS=$'\t' read -r uuid status <<< "$entries"
    MAC_RM_UUID="$uuid"; MAC_RM_STATUS="$status"
    mac_load_bundles
    if mac_uuid_shared "$uuid"; then MAC_RM_REFUSAL=shared; return 0; fi
    if ! row="$(mac_bundle_of_uuid "$uuid")"; then MAC_RM_REFUSAL=outside; return 0; fi
    IFS=$'\t' read -r folder _ _ _ _ tagged <<< "$row"
    if [ "$tagged" != tagged ]; then MAC_RM_REFUSAL=untagged; return 0; fi
    # Only now: a VM setup.sh won't delete anyway needn't be shut down
    if [ "$status" != stopped ]; then MAC_RM_REFUSAL=running; return 0; fi
    MAC_REMOVE_UUID="$uuid"
    MAC_REMOVE_BUNDLE="$UTM_DOCS/$folder.utm"
}

# Refuses VMs --remove mustn't delete, and sets MAC_REMOVE_UUID and
# MAC_REMOVE_BUNDLE for the next steps.
backend_removal_check() {
    local name="$1"
    mac_removal_refusal "$name"
    case "$MAC_RM_REFUSAL" in
      missing)
        die "UTM has no VM named '$name' (names must match exactly; see UTM's list)." ;;
      several)
        die "UTM has $MAC_RM_COUNT VMs named '$name', so setup.sh can't tell which one you mean. Rename the one to keep in UTM, or delete the one you mean there." ;;
      shared)
        die "VM '$name' has the same UUID ($MAC_RM_UUID) as another VM or bundle in UTM (a copy made in Finder keeps it), so setup.sh can't tell which one utmctl would delete. Delete it in UTM instead (right-click it → Delete)." ;;
      outside)
        die "VM '$name' isn't stored in UTM's folder ($(tilde "$UTM_DOCS")), so it wasn't created by setup.sh. If you're sure, delete it in UTM (right-click it → Delete)." ;;
      untagged)
        die "VM '$name' wasn't created by this setup.sh (its notes in UTM lack \"$MAC_VM_TAG\"). If you're sure, delete it in UTM (right-click it → Delete)." ;;
      running)
        [ "$MAC_RM_STATUS" != stopping ] \
            || die "VM '$name' is still shutting down; once UTM shows it as stopped, run $(setup_cmd) --remove $name again."
        die "VM '$name' $(mac_state_text "$MAC_RM_STATUS"); shut it down first ($(backend_shutdown_hint "$name")), then run $(setup_cmd) --remove $name again." ;;
    esac
}

# Why --remove won't delete the VM named $1, for host/common.sh's messages (it
# only looks): "running", or "refused<TAB>REASON"; nothing when it would.
backend_removal_refusal() {
    local reason=""
    mac_removal_refusal "$1"
    case "$MAC_RM_REFUSAL" in
      "")       return 0 ;;
      running)  echo running; return 0 ;;
      missing)  reason="UTM has no VM of exactly that name" ;;
      several)  reason="UTM has $MAC_RM_COUNT VMs of that name, so setup.sh can't tell which one is meant" ;;
      shared)   reason="it has the same UUID as another VM or bundle in UTM (a copy made in Finder keeps it)" ;;
      outside)  reason="it isn't stored in UTM's folder, so setup.sh didn't create it" ;;
      *)        reason="setup.sh didn't create it (its notes in UTM lack \"$MAC_VM_TAG\")" ;;
    esac
    printf 'refused\t%s\n' "$reason"
}

backend_removal_list() {
    local f
    [ -n "${MAC_REMOVE_BUNDLE:-}" ] || backend_removal_check "$1"
    note "The VM '$1' in UTM, and its bundle with everything in it ($(mac_du "$MAC_REMOVE_BUNDLE")):"
    note "  $(tilde "$MAC_REMOVE_BUNDLE")"
    for f in "$MAC_REMOVE_BUNDLE"/Data/*; do
        [ -e "$f" ] || continue
        note "    Data/${f##*/} ($(mac_du "$f"))"
    done
    note "The installer ISO cached in $(tilde "$ISO_CACHE_DIR")/ is kept."
}

backend_remove_vm() {
    local name="$1" i uuid status
    [ -n "${MAC_REMOVE_UUID:-}" ] || backend_removal_check "$name"
    # Checked again: the VM may have been started while its name was typed.
    mac_utm_list_or_die
    IFS=$'\t' read -r uuid status <<< "$(mac_utm_entries "$name")"
    [ "$uuid" = "$MAC_REMOVE_UUID" ] \
        || die "VM '$name' changed in UTM while you confirmed; nothing was deleted. Run $(setup_cmd) --remove $name again."
    [ "$status" = stopped ] \
        || die "VM '$name' $(mac_state_text "$status") now; nothing was deleted. Shut it down first ($(backend_shutdown_hint "$name")), then run $(setup_cmd) --remove $name again."
    info "Deleting VM '$name' with utmctl..."
    "$UTMCTL" delete "$MAC_REMOVE_UUID" \
        || die "utmctl couldn't delete VM '$name' (see above). Delete it in UTM instead (right-click it → Delete)."
    # UTM deletes the bundle itself; wait for that rather than removing files
    # UTM may still have open.
    i=0
    while [ -e "$MAC_REMOVE_BUNDLE" ]; do
        i=$(( i + 1 ))
        (( i < MAC_DELETE_TRIES )) \
            || die "utmctl delete returned, but the bundle is still at $(tilde "$MAC_REMOVE_BUNDLE"). Quit UTM, then move that folder to the Trash."
        sleep 1
    done
    mac_utm_list_or_die
    if mac_utm_lists_uuid "$MAC_REMOVE_UUID"; then
        warn "UTM still lists VM '$name' although its files are gone; quit and reopen UTM to refresh its list."
    fi
}
