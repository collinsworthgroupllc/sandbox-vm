# shellcheck shell=bash
# The host checks: the preconditions, and whether a VM name is taken.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

backend_preconditions() {
    local tool version major
    [ "$(id -u)" != 0 ] \
        || PROBLEMS+=("setup.sh is running as root — run it as yourself, without sudo: UTM and its VMs belong to your login, and utmctl doesn't work under sudo.")

    # python3 renders the UTM config and the disk image. Xcode's python3 is
    # arm64/x86_64 universal, but it won't run in some Rosetta shells.
    if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
        if [ "$MAC_ROSETTA" = true ] || [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ]; then
            PROBLEMS+=("python3 won't run in this Rosetta (x86_64) shell — run setup.sh from a native one: arch -arm64 /bin/bash $(setup_cmd)")
        else
            PROBLEMS+=("python3 (3.9 or newer) is missing — install Apple's Command Line Tools with: xcode-select --install, then run setup.sh again.")
        fi
    fi
    for tool in curl hdiutil plutil xattr uuidgen; do
        command -v "$tool" >/dev/null 2>&1 \
            || PROBLEMS+=("$tool wasn't found; it is part of macOS — check that /usr/bin is on your PATH.")
    done

    if [ ! -d "$UTM_APP" ]; then
        PROBLEMS+=("UTM isn't installed at $UTM_APP — install UTM $UTM_MIN_MAJOR or newer from https://mac.getutm.app or the Mac App Store, then run setup.sh again.")
        return 0
    fi
    version="$(mac_utm_version)" || version=""
    major="${version%%.*}"
    if ! [[ "$major" =~ ^[0-9]+$ ]]; then
        PROBLEMS+=("Couldn't read UTM's version from $UTM_APP/Contents/Info.plist — reinstall UTM $UTM_MIN_MAJOR or newer from https://mac.getutm.app.")
        return 0
    fi
    UTM_VERSION="$version"
    if (( 10#$major < UTM_MIN_MAJOR )); then
        PROBLEMS+=("UTM $version is too old — setup.sh needs UTM $UTM_MIN_MAJOR or newer. Update it (UTM → Check for Updates, or download it from https://mac.getutm.app), then run setup.sh again.")
        return 0
    fi
    [ -f "$EFI_VARS_SRC" ] \
        || PROBLEMS+=("UTM's blank UEFI variable store isn't at $EFI_VARS_SRC — reinstall UTM from https://mac.getutm.app.")
    # This also catches a missing Automation permission (the first utmctl call
    # makes macOS ask for it) and runs from SSH or sudo.
    mac_utm_load_list || PROBLEMS+=("$MAC_UTM_ERROR")
}

# Taken when UTM lists a VM of that name, or a bundle in UTM's folder has that
# folder name or VM name, all ignoring case: macOS folder names ignore case,
# so "<name>.utm" would collide, and two VMs differing only in case are easy
# to confuse.
backend_name_taken() {
    local want uuid status name row folder vname
    want="$(lowercase "$1")"
    [ "$MAC_UTM_LISTED" = true ] || mac_utm_list_or_die
    while IFS=$'\t' read -r uuid status name; do
        [ -n "$uuid" ] || continue
        if [ "$(lowercase "$name")" = "$want" ]; then return 0; fi
    done <<< "$MAC_UTM_LIST"
    [ "$MAC_BUNDLES_LOADED" = true ] || mac_load_bundles
    while IFS= read -r row; do
        IFS=$'\t' read -r folder vname _ <<< "$row"
        [ -n "$folder" ] || continue
        if [ "$(lowercase "$folder")" = "$want" ] || [ "$(lowercase "$vname")" = "$want" ]; then
            return 0
        fi
    done <<< "$MAC_BUNDLES"
    # Also a bundle folder whose config.plist couldn't be read (macOS's [ -e ]
    # ignores case too).
    [ -e "$UTM_DOCS/$1.utm" ]
}

# Why the name $1 is taken although UTM has no VM of exactly that name, and how
# to free it (common.sh asks, and adds "pick another name"): a VM whose name
# differs only in case, or a bundle in UTM's folder. With $2 = note (setup.sh
# goes on with another name), deleting a VM isn't suggested.
backend_name_taken_why() {
    local want uuid status name row folder vname buuid refusal free=""
    want="$(lowercase "$1")"
    while IFS=$'\t' read -r uuid status name; do
        [ -n "$uuid" ] || continue
        if [ "$(lowercase "$name")" = "$want" ]; then
            # --remove is suggested only for a VM it would delete (it needs that VM's exact name)
            if [ "${2:-}" != note ]; then
                refusal="$(removal_refusal "$name")"
                case "$refusal" in
                  "")      free=" (To use the name anyway, delete that VM first: $(setup_cmd) --remove $name.)" ;;
                  running) free=" (To use the name anyway, shut that VM down ($(backend_shutdown_hint "$name")), then delete it: $(setup_cmd) --remove $name.)" ;;
                esac
            fi
            printf '%s' "UTM has a VM named '$name', and names that differ only in upper/lower case clash on macOS (its folder names ignore case).$free"
            return 0
        fi
    done <<< "$MAC_UTM_LIST"
    while IFS= read -r row; do
        IFS=$'\t' read -r folder vname buuid _ <<< "$row"
        [ -n "$folder" ] || continue
        if [ "$(lowercase "$folder")" = "$want" ] || [ "$(lowercase "$vname")" = "$want" ]; then
            break
        fi
        folder="" buuid=""
    done <<< "$MAC_BUNDLES"
    if [ -z "$folder" ]; then
        folder="$1" buuid=""
    fi
    # A bundle UTM does list, under a name its folder doesn't match (UTM writes the characters
    # , / : \ ? % * | " < > of a VM name as "-" in its folder name, and a copied-in bundle keeps
    # its folder name): that VM is one UTM has, so this doesn't suggest deleting it.
    if [ -n "$buuid" ] && [ "$buuid" != - ]; then
        while IFS=$'\t' read -r uuid status name; do
            [ -n "$uuid" ] || continue
            if [ "$(printf '%s' "$uuid" | tr '[:lower:]' '[:upper:]')" = "$buuid" ]; then
                printf '%s' "UTM's folder already has a bundle $(tilde "$UTM_DOCS")/$folder.utm that holds UTM's VM '$name' (its folder name doesn't match its VM name)."
                return 0
            fi
        done <<< "$MAC_UTM_LIST"
    fi
    printf '%s' "UTM's folder already has a VM bundle $(tilde "$UTM_DOCS")/$folder.utm that UTM doesn't list (UTM reads its folder only when it starts). Quit and reopen UTM to see that VM there; if it isn't needed, delete it in UTM or move the bundle to the Trash."
}
