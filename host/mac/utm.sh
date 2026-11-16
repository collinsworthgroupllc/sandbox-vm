# shellcheck shell=bash
# UTM: its version, utmctl and the Automation permission, the VMs it lists, the bundles in
# its folder.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

# The installed UTM's version, e.g. 5.0.8 (read from its Info.plist, which needs
# no Automation permission, unlike "utmctl version").
mac_utm_version() {
    mac_plist_get "$UTM_APP/Contents/Info.plist" CFBundleShortVersionString
}

# What to tell the user when utmctl can't reach UTM from this session at all.
mac_gui_session_help() {
    printf '%s' "utmctl can't reach UTM from this session: it only works in a terminal on the Mac's logged-in desktop, not over SSH, with sudo or before logging in. Open Terminal on the Mac itself and run setup.sh there."
}

# What to tell the user when macOS stops utmctl from talking to UTM.
mac_automation_help() {
    local app="your terminal app"
    # Over SSH macOS refuses the same way, but there's no permission to turn on.
    if [ -n "${SSH_CONNECTION:-}" ]; then
        mac_gui_session_help
        return 0
    fi
    case "${TERM_PROGRAM:-}" in
      Apple_Terminal) app="Terminal" ;;
      iTerm.app) app="iTerm" ;;
      vscode) app="Visual Studio Code" ;;
      WarpTerminal) app="Warp" ;;
    esac
    printf '%s' "macOS doesn't let $app control UTM (its Automation permission is off), so setup.sh can't use utmctl. Turn it on in System Settings → Privacy & Security → Automation → $app → UTM, then run setup.sh again."
    # LaunchServices puts the launching app's bundle id in __CFBundleIdentifier.
    [ -z "${__CFBundleIdentifier:-}" ] \
        || printf '%s' " (Or run: tccutil reset AppleEvents ${__CFBundleIdentifier} — macOS then asks again; click Allow.)"
}

# --help's host section asks UTM for its VMs, which starts UTM if it isn't running, and a help
# command shouldn't start an app. So it's left out then, and this says why. With UTM not installed
# there's nothing to start, and the checks say what's missing.
backend_help_ready() {
    [ -x "$UTMCTL" ] || return 0
    pgrep -x UTM >/dev/null 2>&1 && return 0
    echo "UTM isn't running, so this host's defaults and limits aren't shown: asking UTM for them would start it."
    echo "Open UTM and run this again, or run $(setup_cmd) --dry-run, which starts it."
    return 1
}

# Runs "utmctl list" and keeps one "UUID<TAB>status<TAB>name" line per VM in
# MAC_UTM_LIST. Returns 1 with the reason in MAC_UTM_ERROR when utmctl can't be
# used. utmctl exits 0 even when macOS refused its Apple Events, so its error
# text is checked instead. The first call starts UTM (hidden) if it isn't
# running, and macOS may ask whether this terminal may control UTM.
mac_utm_load_list() {
    local out line status uuid_re='^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12} '
    MAC_UTM_LIST=""
    MAC_UTM_ERROR=""
    MAC_UTM_LISTED=false
    if [ ! -x "$UTMCTL" ]; then
        MAC_UTM_ERROR="UTM isn't installed at $UTM_APP (no $UTMCTL) — install UTM $UTM_MIN_MAJOR or newer from https://mac.getutm.app or the Mac App Store, then run setup.sh again."
        return 1
    fi
    status=0
    out="$("$UTMCTL" list 2>&1)" || status=$?
    # A failed Apple Event prints "Error from event: <description>". The description is in the
    # Mac's language ("OSStatus-Fehler -1743" in German), so only the code is matched; any other
    # failed event (a timeout while UTM starts, say) leaves the list incomplete too.
    case "$out" in
      *"Error from event:"*"-1743"[!0-9]*)
        MAC_UTM_ERROR="$(mac_automation_help)"
        return 1 ;;
      *"Error from event:"*"-600"[!0-9]*)
        MAC_UTM_ERROR="$(mac_gui_session_help)"
        return 1 ;;
      *"Error from event:"*)
        line="${out#*Error from event: }"
        MAC_UTM_ERROR="utmctl couldn't list UTM's VMs: ${line%%$'\n'*} Open UTM once by hand to check it starts, then run setup.sh again."
        return 1 ;;
    esac
    if [ "$status" -ne 0 ]; then
        MAC_UTM_ERROR="utmctl list failed (exit status $status): ${out:-no output}. Open UTM once by hand to check it starts, then run setup.sh again."
        return 1
    fi
    # Each VM line: UUID (36 characters), space, status padded to 8, space,
    # name (which may contain spaces). The header and any notices don't start
    # with a UUID.
    while IFS= read -r line; do
        [[ "$line" =~ $uuid_re ]] || continue
        status="${line:37:8}"
        status="${status%% *}"
        MAC_UTM_LIST="$MAC_UTM_LIST${line:0:36}"$'\t'"$status"$'\t'"${line:46}"$'\n'
    done <<< "$out"
    MAC_UTM_LISTED=true
}

# Like mac_utm_load_list, but dies with the reason (for what can't go on
# without the list, such as --remove, which runs without backend_preconditions).
mac_utm_list_or_die() {
    mac_utm_load_list || die "$MAC_UTM_ERROR"
}

# "UUID<TAB>status" of each VM UTM lists under exactly the name $1 (utmctl
# matches names exactly, so this does too).
mac_utm_entries() {
    local uuid status name
    while IFS=$'\t' read -r uuid status name; do
        if [ -n "$uuid" ] && [ "$name" = "$1" ]; then
            printf '%s\t%s\n' "$uuid" "$status"
        fi
    done <<< "$MAC_UTM_LIST"
}

# Whether utmctl's last list (MAC_UTM_LIST) has the VM with UUID $1.
mac_utm_lists_uuid() {
    local uuid status name
    while IFS=$'\t' read -r uuid status name; do
        if [ -n "$uuid" ] && [ "$uuid" = "$1" ]; then return 0; fi
    done <<< "$MAC_UTM_LIST"
    return 1
}

# Every VM's name UTM lists, one per line (common.sh's check for two VMs with
# the same hostname). Uses utmctl's last list; prints nothing if UTM can't list.
backend_vm_names() {
    local uuid status name
    if [ "${MAC_UTM_LISTED:-false}" != true ]; then
        mac_utm_load_list || return 0
    fi
    while IFS=$'\t' read -r uuid status name; do
        if [ -n "$uuid" ]; then printf '%s\n' "$name"; fi
    done <<< "$MAC_UTM_LIST"
}

# Reads every bundle in UTM's folder into MAC_BUNDLES, one line per bundle:
# folder (without .utm), VM name, UUID (uppercase), CPUCount, MemorySize (MiB),
# and "tagged" if its notes carry MAC_VM_TAG, tab-separated, "-" for anything
# missing. UTM scans this folder only at launch, so a bundle here may not be
# registered yet.
mac_load_bundles() {
    MAC_BUNDLES="$(python3 -I "$MAC_DIR/utm-bundles.py" "$UTM_DOCS" "$MAC_VM_TAG" 2>/dev/null)" || MAC_BUNDLES=""
    MAC_BUNDLES_LOADED=true
}

# The bundle row (see mac_load_bundles) of the VM with UUID $1; fails if no
# bundle in UTM's folder has it.
mac_bundle_of_uuid() {
    local want row folder name uuid rest
    want="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
    while IFS= read -r row; do
        IFS=$'\t' read -r folder name uuid rest <<< "$row"
        [ "$uuid" = "$want" ] || continue
        printf '%s\n' "$row"
        return 0
    done <<< "$MAC_BUNDLES"
    return 1
}

# Whether more than one VM in utmctl's last list, or more than one bundle in UTM's folder, has
# UUID $1. A bundle duplicated in Finder keeps its UUID, and then neither "utmctl delete UUID" nor
# mac_bundle_of_uuid can tell which VM is meant.
mac_uuid_shared() {
    local want uuid row folder vname buuid n=0
    want="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
    while IFS=$'\t' read -r uuid _; do
        [ "$uuid" != "$want" ] || n=$(( n + 1 ))
    done <<< "$(printf '%s' "$MAC_UTM_LIST" | tr '[:lower:]' '[:upper:]')"
    (( n <= 1 )) || return 0
    n=0
    while IFS= read -r row; do
        IFS=$'\t' read -r folder vname buuid _ <<< "$row"
        [ "$buuid" != "$want" ] || n=$(( n + 1 ))
    done <<< "$MAC_BUNDLES"
    (( n > 1 ))
}
