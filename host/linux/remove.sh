# shellcheck shell=bash
# Removing a VM: what goes (its files, storage pool, NVRAM, TPM), the checks, the removal.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# A pool's folder.
LINUX_PY_POOL_DIR='
import sys
import xml.etree.ElementTree as ET
print(ET.fromstring(sys.stdin.read()).findtext("./target/path") or "")
'

# The libvirt storage pool whose folder is exactly $1 (virt-install made one for the VM's folder).
linux_pool_for_dir() {
    local pool target=""
    while IFS= read -r pool; do
        [ -n "$pool" ] || continue
        target="$(linux_virsh_ro pool-dumpxml "$pool" 2>/dev/null | python3 -I -c "$LINUX_PY_POOL_DIR" 2>/dev/null)" \
            || continue
        if [ "$target" = "$1" ]; then
            echo "$pool"
            return 0
        fi
    done < <(linux_virsh_ro pool-list --all --name 2>/dev/null)
    return 1
}

# linux_rm_others_resolved: adds to LINUX_RM_OTHERS each of its paths with symlinks and .. resolved,
# so a file another VM names another way still counts
linux_rm_others_resolved() {
    # As bytes, so a file name that isn't UTF-8 doesn't stop it
    LINUX_RM_OTHERS="$LINUX_RM_OTHERS$(python3 -I -c '
import os, sys
for line in sys.stdin.buffer.read().splitlines():
    path, _, name = line.partition(b"\t")
    if path:
        sys.stdout.buffer.write(os.path.realpath(path) + b"\t" + name + b"\n")
' <<<"$LINUX_RM_OTHERS")"$'\n'
}

# Adds file $1 to what removing the VM deletes, unless it's gone already, listed already, or
# another VM uses it too (LINUX_RM_OTHERS: "PATH<TAB>VM" lines, each path also with its symlinks
# and .. resolved: a backing file is often named relative to its overlay's folder).
linux_rm_add() {
    local f="$1" user="" listed real
    [ -e "$f" ] || return 0
    real="$(python3 -I -c 'import os, sys; sys.stdout.buffer.write(os.path.realpath(os.fsencode(sys.argv[1])))' "$f")" ||
        real="$f"
    # Through the environment: awk -v would read a backslash in a path as an escape
    user="$(P="$f" R="$real" awk -F'\t' '$1 == ENVIRON["P"] || $1 == ENVIRON["R"] {print $2; exit}' <<<"$LINUX_RM_OTHERS")"
    if [ -n "$user" ]; then
        LINUX_RM_KEPT+=("$f: the VM '$user' uses it too")
        return 0
    fi
    for listed in ${LINUX_RM_FILES[@]+"${LINUX_RM_FILES[@]}"}; do
        [ "$listed" != "$f" ] || return 0
    done
    LINUX_RM_FILES+=("$f")
}

# Adds $1 to the things undefine removes along with the VM, using virsh flag $2.
linux_rm_extra() {
    LINUX_RM_FLAGS+=("$2")
    linux_append LINUX_RM_EXTRAS "$1"
}

# Works out what removing the VM named $1 deletes, into LINUX_RM_*:
#   - its file disks (except one another VM also uses)
#   - in its folder: seed.iso, serial.log and its other log files there
#   - its UEFI variables, TPM state, snapshot/checkpoint metadata and saved state (by undefine)
#   - the folder and its storage pool, once empty, if setup.sh made the folder.
# CD-ROM images are never deleted (the installer ISO is shared), except its own seed.iso. The
# folder comes from the description only when it really is where the VM's disk is.
linux_plan_removal() {
    local name="$1" xml="" kind a b c d f re entry other_uuid other_name path nvram="" tpm=false
    local logs=() listing="" dir made
    LINUX_RM_NAME="$name"
    LINUX_RM_UUID="$(linux_domain_uuid "$name")" || die "There's no VM named '$name' (see: $LINUX_VIRSH list --all)."
    xml="$(linux_virsh_ro dumpxml --inactive "$LINUX_RM_UUID")" || die "Couldn't read the definition of VM '$name'."
    LINUX_RM_DESC=""; LINUX_RM_TAGGED=false; LINUX_RM_DISKS=(); LINUX_RM_FILES=(); LINUX_RM_KEPT=()
    LINUX_RM_FLAGS=(); LINUX_RM_EXTRAS=""; LINUX_RM_DIR=""; LINUX_RM_DIR_OURS=false; LINUX_RM_POOL=""
    LINUX_RM_OTHERS=""
    while IFS=$'\t' read -r kind a b c d; do
        case "$kind" in
          desc)  [ "$a" = - ] || LINUX_RM_DESC="$a" ;;
          disk)  if [ "$b" != disk ]; then
                     :      # a CD-ROM
                 elif [ "$a" = file ] && [ "$d" != - ]; then
                     LINUX_RM_DISKS+=("$c$LINUX_TAB$d")
                 else
                     LINUX_RM_KEPT+=("disk $c ($a ${d#-}): not a plain file; remove it yourself if you want it gone")
                 fi ;;
          log)   [ "$a" = - ] || case " ${logs[*]:-} " in *" $a "*) ;; *) logs+=("$a") ;; esac ;;
          nvram) nvram="$a" ;;
          tpm)   tpm=true ;;
        esac
    done < <(printf '%s\n' "$xml" | python3 -I "$LINUX_DIR/domain-xml.py")
    case "$LINUX_RM_DESC" in "$LINUX_TAG"*) LINUX_RM_TAGGED=true ;; esac

    # The VM's folder: the one its description names, if a disk of it is there. A shared folder
    # (/var/lib/libvirt/images...) is never removed, whatever the description says.
    re='files in (/[^ ;()]+)( \(folder made by setup\.sh\))?;'
    if [[ "$LINUX_RM_DESC" =~ $re ]]; then
        dir="${BASH_REMATCH[1]}"
        made="${BASH_REMATCH[2]}"
        for entry in ${LINUX_RM_DISKS[@]+"${LINUX_RM_DISKS[@]}"}; do
            [ "$(dirname "${entry#*"$LINUX_TAB"}")" = "$dir" ] || continue
            LINUX_RM_DIR="$dir"
            if [ -n "$made" ] && ! linux_shared_folder "$dir"; then
                LINUX_RM_DIR_OURS=true
            fi
        done
    fi

    # Files another VM also uses stay. Without the list of the other VMs, that can't be told
    linux_scan_domain_files
    [ "$LINUX_DOM_SCAN" = ok ] ||
        die "libvirt didn't list its VMs and their disks, so setup.sh can't tell which files other VMs use. Nothing was deleted; try again."
    for entry in ${LINUX_DOM_FILES[@]+"${LINUX_DOM_FILES[@]}"}; do
        IFS=$'\t' read -r other_uuid other_name _ _ path <<<"$entry"
        [ "$other_uuid" = "$LINUX_RM_UUID" ] || LINUX_RM_OTHERS="$LINUX_RM_OTHERS$path$LINUX_TAB$other_name"$'\n'
    done
    linux_rm_others_resolved
    for entry in ${LINUX_RM_DISKS[@]+"${LINUX_RM_DISKS[@]}"}; do
        linux_rm_add "${entry#*"$LINUX_TAB"}"
    done
    if [ -n "$LINUX_RM_DIR" ]; then
        linux_rm_add "$LINUX_RM_DIR/seed.iso"
        linux_rm_add "$LINUX_RM_DIR/serial.log"
        LINUX_RM_POOL="$(linux_pool_for_dir "$LINUX_RM_DIR")" || LINUX_RM_POOL=""
    fi
    for f in ${logs[@]+"${logs[@]}"}; do
        if [ -n "$LINUX_RM_DIR" ] && [ "$(dirname "$f")" = "$LINUX_RM_DIR" ]; then
            linux_rm_add "$f"
        elif [ -e "$f" ]; then
            LINUX_RM_KEPT+=("$f: a log outside the VM's folder")
        fi
    done

    # What undefine removes along with the definition.
    [ -z "$nvram" ] || linux_rm_extra "its UEFI variables" --nvram
    if [ "$tpm" = true ]; then
        listing="$(linux_virsh_ro help undefine 2>/dev/null)" || listing=""
        case "$listing" in *--tpm*) linux_rm_extra "its TPM state" --tpm ;; esac
    fi
    listing="$(linux_virsh_ro snapshot-list "$LINUX_RM_UUID" --name 2>/dev/null)" || listing=""
    [ -z "${listing//[[:space:]]/}" ] || linux_rm_extra "its snapshots" --snapshots-metadata
    listing="$(linux_virsh_ro checkpoint-list "$LINUX_RM_UUID" --name 2>/dev/null)" || listing=""
    [ -z "${listing//[[:space:]]/}" ] || linux_rm_extra "its checkpoints" --checkpoints-metadata
    listing="$(linux_virsh_ro dominfo "$LINUX_RM_UUID" 2>/dev/null)" || listing=""
    re='Managed save: *yes'
    if [[ "$listing" =~ $re ]]; then
        linux_rm_extra "its saved state" --managed-save
    fi
}

# Why --remove won't delete the VM named $1, once linux_plan_removal has looked at it: "untagged"
# (setup.sh didn't make it) or "running" in LINUX_RM_REFUSAL; empty when it would.
linux_removal_refusal() {
    LINUX_RM_REFUSAL=""
    if [ "$LINUX_RM_TAGGED" != true ]; then
        LINUX_RM_REFUSAL=untagged
    elif backend_vm_running "$1"; then
        LINUX_RM_REFUSAL=running
    fi
}

# Refuses VMs setup.sh didn't make (and running ones, again: common.sh checks that first).
backend_removal_check() {
    linux_plan_removal "$1"
    linux_removal_refusal "$1"
    case "$LINUX_RM_REFUSAL" in
      untagged) die "VM '$1' wasn't created by setup.sh (its description in libvirt doesn't start with \"$LINUX_TAG\"), so setup.sh won't delete it. If you're sure, delete it in Virtual Machine Manager." ;;
      running)  die "VM '$1' is running; shut it down first ($(backend_shutdown_hint "$1")), then run this again." ;;
    esac
}

# Why --remove won't delete the VM named $1, for common.sh's messages (it only looks): "running",
# or "refused<TAB>REASON"; nothing when it would.
backend_removal_refusal() {
    linux_plan_removal "$1"
    linux_removal_refusal "$1"
    case "$LINUX_RM_REFUSAL" in
      untagged) printf 'refused\t%s\n' "setup.sh didn't create it (its description in libvirt doesn't start with \"$LINUX_TAG\")" ;;
      running)  echo running ;;
    esac
}

# What a removal deletes, as one string, to check nothing changed between listing and deleting.
linux_rm_summary() {
    echo "${LINUX_RM_UUID:-}|${LINUX_RM_FILES[*]:-}|${LINUX_RM_FLAGS[*]:-}|$LINUX_RM_DIR|$LINUX_RM_DIR_OURS|$LINUX_RM_POOL"
}

backend_removal_list() {
    local entry f target size blk cap alloc pool
    [ "$LINUX_RM_NAME" = "$1" ] || linux_plan_removal "$1"
    LINUX_RM_SHOWN="$(linux_rm_summary)"
    note "its definition in libvirt (Virtual Machine Manager)${LINUX_RM_EXTRAS:+, with $LINUX_RM_EXTRAS}"
    for f in ${LINUX_RM_FILES[@]+"${LINUX_RM_FILES[@]}"}; do
        size=""
        for entry in ${LINUX_RM_DISKS[@]+"${LINUX_RM_DISKS[@]}"}; do
            [ "${entry#*"$LINUX_TAB"}" = "$f" ] || continue
            target="${entry%%"$LINUX_TAB"*}"
            blk="$(linux_virsh_ro domblkinfo "$LINUX_RM_UUID" "$target" 2>/dev/null)" || blk=""
            cap="$(awk '/^Capacity:/ {print $2}' <<<"$blk")"
            alloc="$(awk '/^Allocation:/ {print $2}' <<<"$blk")"
            if [[ "$cap" =~ ^[0-9]+$ && "$alloc" =~ ^[0-9]+$ ]]; then
                size=" (disk $target: $(fmt_bytes "$cap"), $(fmt_bytes "$alloc") in use)"
            fi
        done
        if [ -n "$LINUX_RM_DIR" ]; then
            case "$f" in "$LINUX_RM_DIR"/*) ;; *) size="$size - outside the VM's folder" ;; esac
        fi
        note "$f$size"
    done
    if [ "$LINUX_RM_DIR_OURS" = true ]; then
        pool=""
        [ -z "$LINUX_RM_POOL" ] || pool=" and its libvirt storage pool \"$LINUX_RM_POOL\""
        note "the folder $LINUX_RM_DIR$pool, if nothing else is left in it"
    fi
    note "Kept: the installer ISO in $ISO_CACHE_DIR (for the next VM)."
    for entry in ${LINUX_RM_KEPT[@]+"${LINUX_RM_KEPT[@]}"}; do
        note "Kept: $entry"
    done
}

backend_remove_vm() {
    local name="$1" f left="" pool_info="" running_re='State: *running' shown="${LINUX_RM_SHOWN:-}"
    linux_plan_removal "$name"
    [ "$LINUX_RM_TAGGED" = true ] || die "VM '$name' wasn't created by setup.sh, so setup.sh won't delete it."
    # Delete only what the list showed: if the VM changed since, start over.
    if [ -n "$shown" ] && [ "$shown" != "$(linux_rm_summary)" ]; then
        die "VM '$name' changed since its files were listed; nothing was deleted. Run $(setup_cmd) --remove $name again."
    fi
    linux_virsh uri >/dev/null 2>&1 \
        || die "Can't change libvirt's VMs: this login session isn't in the libvirt group. Run $(linux_prepare_cmd) if you haven't, then log out and back in. Nothing was deleted."
    # sudo first: its password prompt can take a while, and the VM may be started meanwhile.
    sudo -v || die "sudo failed: a wrong password, or this account may not use sudo. setup.sh needs it to delete the VM's files; if you may not use it, $(linux_sudo_hint). Nothing was deleted."
    # Checked once more right before the change: never touch a VM that's in use.
    if backend_vm_running "$name"; then
        die "VM '$name' is running; shut it down first ($(backend_shutdown_hint "$name")), then run this again. Nothing was deleted."
    fi
    info "Removing VM '$name' from libvirt..."
    linux_virsh undefine "$LINUX_RM_UUID" ${LINUX_RM_FLAGS[@]+"${LINUX_RM_FLAGS[@]}"} >/dev/null \
        || die "virsh undefine failed (see above); nothing was deleted."
    # undefine doesn't stop a VM that is running: libvirt then keeps it (as a transient VM) until it
    # stops. If it was started in the last moment, its files must stay.
    if linux_virsh_ro domstate "$LINUX_RM_UUID" >/dev/null 2>&1; then
        die "VM '$name' was started while it was being removed: libvirt dropped its definition, but it keeps running until it shuts down, so none of its files were deleted. Once it's off, delete them yourself (sudo rm): ${LINUX_RM_FILES[*]:-none}"
    fi
    for f in ${LINUX_RM_FILES[@]+"${LINUX_RM_FILES[@]}"}; do
        sudo rm -f -- "$f" || warn "Couldn't delete $f."
    done
    if [ -n "$LINUX_RM_DIR" ] && [ -d "$LINUX_RM_DIR" ]; then
        left="$(ls -A "$LINUX_RM_DIR" 2>/dev/null)" || left="?"
        if [ "$LINUX_RM_DIR_OURS" = true ] && [ -z "$left" ]; then
            sudo rmdir -- "$LINUX_RM_DIR" || warn "Couldn't delete the folder $LINUX_RM_DIR."
            if [ -n "$LINUX_RM_POOL" ]; then
                pool_info="$(linux_virsh_ro pool-info "$LINUX_RM_POOL" 2>/dev/null)" || pool_info=""
                if [[ "$pool_info" =~ $running_re ]]; then
                    linux_virsh pool-destroy "$LINUX_RM_POOL" >/dev/null || warn "Couldn't stop storage pool '$LINUX_RM_POOL'."
                fi
                linux_virsh pool-undefine "$LINUX_RM_POOL" >/dev/null || warn "Couldn't remove storage pool '$LINUX_RM_POOL'."
            fi
        else
            if [ -n "$left" ]; then
                note "Kept the folder $LINUX_RM_DIR: it still holds $(echo "$left" | tr '\n' ' ')"
            else
                note "Kept the empty folder $LINUX_RM_DIR: it was there before setup.sh put the VM in it."
            fi
            # Drop libvirt's cached entries for the deleted files.
            [ -z "$LINUX_RM_POOL" ] || linux_virsh pool-refresh "$LINUX_RM_POOL" >/dev/null 2>&1 || true
        fi
    fi
}
