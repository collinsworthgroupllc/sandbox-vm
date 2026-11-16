# shellcheck shell=bash
# The VM's name: the rules, clashes with existing VMs and host names, picking a free one.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

valid_name() { [[ "$1" =~ $NAME_RE ]]; }

name_rules_text() {
    echo "use 1 to 63 letters (A-Z, a-z), digits, '.', '_' or '-', starting with a letter or digit (no spaces)"
}

# hostname_of NAME: lowercase, '.' and '_' → '-', no trailing '-' (a hostname can't end in one)
hostname_of() {
    local h
    h="$(lowercase "$1" | tr '._' '--')"
    while [ "${h%-}" != "$h" ]; do
        h="${h%-}"
    done
    echo "$h"
}

# load_vm_hostnames: VM_HOSTNAMES, a "HOSTNAME<TAB>NAME" line for each VM on this host, with the
# hostname setup.sh gives a VM of that name. The names come from backend_vm_names. If it can't list
# them, the list is empty and the summary warns that hostnames weren't checked.
load_vm_hostnames() {
    local name names
    VM_HOSTNAMES=""
    if ! names="$(backend_vm_names 2>/dev/null)"; then
        [ -n "${VM_LIST_WARNED:-}" ] ||
            WARNINGS+=("Couldn't list this host's VMs, so setup.sh couldn't check that no other VM gets the same hostname.")
        VM_LIST_WARNED=true
        return 0
    fi
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        VM_HOSTNAMES="$VM_HOSTNAMES$(hostname_of "$name")"$'\t'"$name"$'\n'
    done <<EOF
$names
EOF
}

# hostname_clash NAME: the name of another VM (in VM_HOSTNAMES) that gets the same hostname as NAME
# (a.b and a-b, Dev and dev), on stdout; fails if there's none. Two VMs with one hostname clash in
# the network's DNS (it gives the name to one of them) and look alike in shell prompts.
hostname_clash() {
    local want host name
    want="$(hostname_of "$1")"
    while IFS=$'\t' read -r host name; do
        if [ -n "$name" ] && [ "$name" != "$1" ] && [ "$host" = "$want" ]; then
            printf '%s\n' "$name"
            return 0
        fi
    done <<EOF
$VM_HOSTNAMES
EOF
    return 1
}

# removal_refusal NAME: why --remove won't delete the VM named NAME, on stdout: nothing when it
# would, "running", "refused<TAB>REASON", or "unknown". From backend_removal_refusal, in a subshell:
# it only looks.
removal_refusal() {
    local out
    out="$( (backend_removal_refusal "$1") 2>/dev/null)" || out=unknown
    printf '%s' "$out"
}

# free_name_like NAME: a free name for a new VM that looks like NAME, on stdout: its trailing
# number counted up (sb-agent-test2 -> sb-agent-test3, vm09 -> vm10), else -2, -3... added
# (dev -> dev-2); fails if none of the next 99 is free. Run it in a subshell: backend_name_taken
# may keep what it looked up.
free_name_like() {
    local re='^(.*[^0-9])([0-9]{1,9})$' base n=2 width=1 i name
    if [[ "$1" =~ $re ]]; then
        base="${BASH_REMATCH[1]}"
        width=${#BASH_REMATCH[2]}
        n=$(( 10#${BASH_REMATCH[2]} + 1 ))
    else
        base="$1-"
    fi
    load_vm_hostnames
    for (( i = 0; i < 99; i++ )); do
        printf -v name '%s%0*d' "$base" "$width" "$n"
        n=$((n + 1))
        valid_name "$name" || return 1
        if ! backend_name_taken "$name" && ! hostname_clash "$name" >/dev/null; then
            printf '%s' "$name"
            return 0
        fi
    done
    return 1
}

# create_cmd_named NAME [DIR]: the command line setup.sh was run with, ready to paste, with -n NAME
# in place of the name it was given (and --storage DIR in place of its folder, with DIR), without -y
# and --dry-run (it's for creating the VM, after the summary and its question), and with the
# UBUNTU_RELEASE it was run with, if one was set
create_cmd_named() {
    local cmd="" skip=false arg
    case "${RELEASE_GIVEN:-latest}" in
      latest) ;;
      *) cmd="UBUNTU_RELEASE=$(shell_quote "$RELEASE_GIVEN") " ;;
    esac
    cmd="$cmd$(shown_path "$SETUP_CMD") -n $(shell_quote "$1")"
    for arg in ${SETUP_ARGS[@]+"${SETUP_ARGS[@]}"}; do
        if [ "$skip" = true ]; then
            skip=false
            continue
        fi
        case "$arg" in
          -y|--yes|--dry-run|--name=*) continue ;;
          -n|--name) skip=true; continue ;;
          --storage=*) [ -z "${2:-}" ] || continue ;;
          --storage) [ -z "${2:-}" ] || { skip=true; continue; } ;;
        esac
        cmd="$cmd $(shell_quote "$arg")"
    done
    # (a STORAGE= line in a --config file is overridden by the option)
    [ -z "${2:-}" ] || cmd="$cmd --storage $2"
    printf '%s\n' "$cmd"
}

# another_name_cmd NAME [DIR]: for the messages that stop setup.sh over the taken name NAME, the
# command that creates the VM under a free name like NAME instead (else the next default one, else
# the placeholder NEWNAME), and in the folder DIR if given, as an indented line to paste
another_name_cmd() {
    local name
    name="$( (free_name_like "$1") 2>/dev/null)" || name=""
    [ -n "$name" ] || name="$( (pick_default_name && printf '%s' "$VM_NAME") 2>/dev/null)" || name=""
    printf '      %s' "$(create_cmd_named "${name:-NEWNAME}" "${2:-}")"
}

# iso_kept_note: a sentence saying the next VM won't download the installer ISO again, when this
# release's ISO is cached (--remove never deletes the cache); empty when it isn't cached yet
iso_kept_note() {
    [ -f "${ISO_CACHE_DIR:-/nonexistent}/${ISO_FILENAME:-none}" ] || return 0
    printf ' The installer ISO is cached in %s and --remove keeps it, so neither way downloads it again.' "$(tilde "$ISO_CACHE_DIR")"
}

# pick_default_name: sets VM_NAME to the first xubuntu<YY>-sb<N> that isn't taken and whose
# hostname no other VM gets; fails if sb1 to sb999 all are. Each name skipped although no VM has it
# gets a line in NAME_NOTES, so leftovers that hold a name up are named rather than skipped silently.
pick_default_name() {
    local n=1 name other
    NAME_NOTES=()
    load_vm_hostnames
    while [ "$n" -le 999 ]; do
        name="xubuntu${RELEASE_YY}-sb$n"
        if ! backend_name_taken "$name"; then
            if ! other="$(hostname_clash "$name")"; then
                VM_NAME="$name"
                return 0
            fi
            NAME_NOTES+=("Skipped the name $name: VM '$other' already has its hostname, $(hostname_of "$name") (if setup.sh made it).")
        elif ! backend_vm_exists "$name"; then
            NAME_NOTES+=("Skipped the name $name: $(backend_name_taken_why "$name" note)")
        fi
        n=$((n + 1))
    done
    return 1
}

choose_name() {
    local refusal other setup cmd newdir more remove_after tab=$'\t'
    NAME_NOTES=()
    if [ -n "$OPT_NAME" ]; then
        valid_name "$OPT_NAME" || die "VM name '$OPT_NAME'${NAME_WHERE:+ ($NAME_WHERE)} isn't allowed: $(name_rules_text)."
        if backend_name_taken "$OPT_NAME"; then
            # Stop, and leave the VM as it is. The way to replace it that keeps it until the new
            # one works: a new VM under another name first, then --remove for the old one.
            # --remove only helps when there's a VM of exactly that name, and one --remove would
            # delete: ask the backend why not (it only looks), so the hint isn't a dead end
            setup="$(shown_path "$SETUP_CMD")"
            # A --storage folder that holds a VM's files (the old VM's, most likely) can't take the
            # new VM: its command gets --storage NEWDIR, and the message ends saying so
            newdir=""; more=""
            if [ -n "${OPT_STORAGE:-}" ] && type backend_storage_has_vm_files >/dev/null 2>&1 \
                    && backend_storage_has_vm_files "$OPT_STORAGE"; then
                newdir=NEWDIR
                more=$'\n'"    In place of NEWDIR, give the new VM a folder of its own: the one from $STORAGE_SHOWN holds a VM's files."
            fi
            cmd="$(another_name_cmd "$OPT_NAME" "$newdir")"
            if backend_vm_exists "$OPT_NAME"; then
                refusal="$(removal_refusal "$OPT_NAME")"
                case "$refusal" in
                  "")
                    remove_after=$'\n'"$cmd"$'\n'"      $setup --remove $OPT_NAME"$'\n'"    To keep the name (or if both VMs don't fit on this host at once),"
                    die "VM '$OPT_NAME' already exists, and setup.sh leaves it as it is. To replace it, create the new VM under another name first," \
                        "then, once it works, delete the old one:$remove_after delete the old VM first, then run setup.sh again.$(iso_kept_note)$more" ;;
                  running)
                    remove_after=$'\n'"$cmd"$'\n'"      $setup --remove $OPT_NAME"$'\n'"    To keep the name (or if both VMs don't fit on this host at once),"
                    die "VM '$OPT_NAME' already exists and isn't shut down; setup.sh leaves it as it is. To replace it, create the new VM under another name first," \
                        "then, once it works, shut the old one down ($(backend_shutdown_hint "$OPT_NAME")) and delete it:$remove_after" \
                        "shut the old VM down and delete it first, then run setup.sh again.$(iso_kept_note)$more" ;;
                  refused"$tab"*)
                    die "VM '$OPT_NAME' already exists, and setup.sh won't replace or delete it: ${refusal#*"$tab"}. Create the new VM under another name:"$'\n'"$cmd"$'\n'"    Once it works, delete the old VM yourself if you no longer need it.$more" ;;
                  *)
                    die "VM '$OPT_NAME' already exists, and setup.sh can't tell whether --remove could delete it ($setup --remove $OPT_NAME --dry-run says). Create the new VM under another name:"$'\n'"$cmd$more" ;;
                esac
            fi
            die "The name '$OPT_NAME' can't be used: $(backend_name_taken_why "$OPT_NAME") Create the VM under another name instead:"$'\n'"$cmd$more"
        fi
        VM_NAME="$OPT_NAME"
        load_vm_hostnames
        if other="$(hostname_clash "$VM_NAME")"; then
            WARNINGS+=("VM '$other' has the hostname $(hostname_of "$VM_NAME") too (if setup.sh made it), so the network's DNS gives that name to only one of the two, and their shell prompts look the same. To avoid that, pick another name with -n NAME.")
        fi
    else
        pick_default_name \
            || die "xubuntu${RELEASE_YY}-sb1 to xubuntu${RELEASE_YY}-sb999 are all taken; name the VM with -n NAME."
    fi
    VM_HOSTNAME="$(hostname_of "$VM_NAME")"
}
