#!/bin/bash
# host/linux/prepare-host.sh and unprepare-host.sh must change only what's theirs, and ask before
# removing anything.
#
# They install and remove packages on the real system, so this never runs or sources them, and
# neither should any test on a host. It reads their text, and copies out a few functions, which it
# runs on files in a temp folder, with gsettings, dpkg, virsh and sudo replaced.

# The copied functions call the stand-ins and read variables set here, and some patterns hold a
# literal $
# shellcheck disable=SC2016,SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
PREPARE="$REPO_DIR/host/linux/prepare-host.sh"
UNPREPARE="$REPO_DIR/host/linux/unprepare-host.sh"

# code FILE: FILE without its comment lines
code() { grep -vE '^[[:space:]]*#' "$1"; }

# --- What they do to the host's packages ---
for file in "$PREPARE" "$UNPREPARE"; do
    name="${file##*/}"
    if code "$file" | grep -qE 'apt(-get)?[[:space:]]+(upgrade|full-upgrade|dist-upgrade)'; then
        bad "$name upgrades the host's packages"
    fi
    if code "$file" | grep -E 'apt(-get)?[[:space:]]+(purge|remove|autoremove)' | grep -qE '[[:space:]](-y|--yes)([[:space:]]|$)'; then
        bad "$name removes packages without asking"
    fi
done
code "$PREPARE" | grep -q 'autoremove' && bad "prepare-host.sh removes unrelated packages"
code "$UNPREPARE" | grep -qF 'libvirt*' && bad "unprepare-host.sh removes packages by pattern"
code "$UNPREPARE" | grep -q 'bridge-utils' && bad "unprepare-host.sh removes bridge-utils, which prepare-host.sh doesn't install"

# Everything it removes by name, prepare-host.sh installs
installed="$(code "$PREPARE" | sed -n 's/.*apt install -y --install-recommends //p')"
removed="$(sed -n 's/^PACKAGES=(\(.*\))$/\1/p' "$UNPREPARE")"
[ -n "$installed" ] || bad "couldn't find what prepare-host.sh installs"
[ -n "$removed" ] || bad "couldn't find what unprepare-host.sh removes"
for package in $removed; do
    case " $installed " in
        *" $package "*) ;;
        *) bad "unprepare-host.sh removes $package, which prepare-host.sh doesn't install" ;;
    esac
done

# --- The ~/.xsessionrc block ---
fn="$(sed -n '/^remove_nograb_block() {$/,/^}$/p' "$UNPREPARE")"
if [ -z "$fn" ]; then
    bad "unprepare-host.sh doesn't remove prepare-host.sh's ~/.xsessionrc block"
else
    # Only defines the function: nothing else in unprepare-host.sh is copied
    eval "$fn"
    # The block exactly as prepare-host.sh writes it
    sed -n "/<<'XSESSIONRC'\$/,/^XSESSIONRC\$/p" "$PREPARE" | sed '1d;$d' >"$T/block"
    grep -q 'SPICE_NOGRAB' "$T/block" || bad "couldn't find prepare-host.sh's block"

    # removes NAME: the block goes from $T/rc, which must then match $T/want byte for byte
    removes() {
        remove_nograb_block "$T/rc" >"$T/out" 2>&1 || bad "$1: it failed"
        cmp -s "$T/rc" "$T/want" || bad "$1: wrong file afterwards"
    }

    printf 'export MINE=1\n' >"$T/want"
    cat "$T/want" "$T/block" >"$T/rc"
    chmod 640 "$T/rc"
    removes "after your own lines"
    [ -n "$(find "$T/rc" -perm 640)" ] || bad "the file's permissions changed"

    printf 'export MINE=1' >"$T/want"
    cat "$T/want" "$T/block" >"$T/rc"
    removes "after a last line with no newline"

    { printf 'export BEFORE=1\n'; cat "$T/block"; printf 'export AFTER=1\n'; } >"$T/rc"
    printf 'export BEFORE=1\nexport AFTER=1\n' >"$T/want"
    removes "between your own lines"

    : >"$T/want"
    cat "$T/block" >"$T/rc"
    removes "alone in the file"

    # A dotfiles manager's symlink stays a symlink
    mkdir "$T/dotfiles"
    { printf 'export MINE=1\n'; cat "$T/block"; } >"$T/dotfiles/xsessionrc"
    ln -s "$T/dotfiles/xsessionrc" "$T/link"
    remove_nograb_block "$T/link" >/dev/null 2>&1 || bad "symlink: it failed"
    [ -L "$T/link" ] || bad "symlink: replaced by a file"
    printf 'export MINE=1\n' >"$T/want"
    cmp -s "$T/dotfiles/xsessionrc" "$T/want" || bad "symlink: wrong file afterwards"

    # What it must leave alone
    sed 's/Alt+Tab/Alt-Tab/' "$T/block" >"$T/rc"
    cp "$T/rc" "$T/want"
    removes "an edited block"
    grep -q SPICE_NOGRAB "$T/out" || bad "an edited block: no note that it's still there"

    printf 'export SPICE_NOGRAB=1\n' >"$T/rc"
    cp "$T/rc" "$T/want"
    removes "your own setting"
    grep -q SPICE_NOGRAB "$T/out" || bad "your own setting: no note that it's still there"

    printf 'export MINE=1\n' >"$T/rc"
    cp "$T/rc" "$T/want"
    removes "no block"
    [ ! -s "$T/out" ] || bad "no block: it printed something"

    remove_nograb_block "$T/none" >/dev/null 2>&1 || bad "no file: it failed"
    [ ! -e "$T/none" ] || bad "no file: it made one"
fi

# --- virt-manager's settings ---
# The settings prepare-host.sh sets are the ones unprepare-host.sh resets, with the same values
set="$(code "$PREPARE" | grep -oE 'set_virt_manager [^ ;(]+ [^ ;]+ [^ ;]+' | sed 's/^set_virt_manager //' | sort)"
listed="$(sed -n '/^SETTINGS=($/,/^)$/p' "$UNPREPARE" | sed -n 's/^ *"\(.*\)"$/\1/p' | sort)"
[ -n "$set" ] || bad "couldn't find the settings prepare-host.sh sets"
[ "$set" = "$listed" ] || bad "unprepare-host.sh resets '$listed', but prepare-host.sh sets '$set'"
# ... before virt-manager, and with it gsettings' schema, is gone
reset_at="$(code "$UNPREPARE" | grep -nx 'reset_settings' | cut -d: -f1)"
purge_at="$(code "$UNPREPARE" | grep -n 'sudo apt purge' | head -n 1 | cut -d: -f1)"
if [ -z "$reset_at" ] || [ -z "$purge_at" ] || [ "$reset_at" -ge "$purge_at" ]; then
    bad "unprepare-host.sh doesn't reset the settings before it removes virt-manager"
fi
code "$UNPREPARE" | grep -q 'config/virt-manager' && bad "unprepare-host.sh deletes ~/.config/virt-manager, which prepare-host.sh doesn't write"

# reset_settings, copied out and run with gsettings replaced: VALUES holds what get answers, one
# "SCHEMA KEY VALUE" line each; no line means get fails
for name in reset_settings libvirt_left pool_folders remove_all_but_pools; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$UNPREPARE")"
    [ -n "$fn" ] || bad "unprepare-host.sh has no $name"
    eval "$fn"
done
eval "$(sed -n '/^SETTINGS=($/,/^)$/p' "$UNPREPARE")"
gsettings() {
    case "$1" in
      get) awk -v s="$2" -v k="$3" '$1 == s && $2 == k { print $3; found = 1 } END { exit !found }' "$T/values" ;;
      reset)
        echo "$2 $3" >>"$T/reset"
        [ "${RESET_FAILS:-}" != true ] || return 1
        # Without a D-Bus session, reset exits 0 and changes nothing
        [ "${RESET_IGNORED:-}" = true ] || awk -v s="$2" -v k="$3" '!($1 == s && $2 == k)' "$T/values" >"$T/values.new"
        [ "${RESET_IGNORED:-}" = true ] || mv "$T/values.new" "$T/values" ;;
      # The schemas installed: virt-manager's, unless SCHEMAS_GONE (it was removed)
      list-schemas) [ "${SCHEMAS_GONE:-}" = true ] || printf '%s\n' "${SETTINGS[@]}" | cut -d' ' -f1 | sort -u ;;
      *) echo "unexpected gsettings $*" >>"$T/reset"; return 1 ;;
    esac
}
resets() {   # resets NAME WANT: reset_settings resets exactly WANT (SCHEMA KEY lines, sorted)
    : >"$T/reset"
    reset_settings >"$T/out" 2>&1
    [ "$(sort "$T/reset")" = "$2" ] || bad "$1: reset '$(sort "$T/reset" | tr '\n' ';')'"
}
printf '%s\n' "${SETTINGS[@]}" >"$T/values"
resets "as prepare-host.sh set them" "$(printf '%s\n' "${SETTINGS[@]}" | cut -d' ' -f1,2 | sort)"
[ ! -s "$T/out" ] || bad "as prepare-host.sh set them: it printed $(cat "$T/out")"
printf '%s\n' "org.virt-manager.virt-manager system-tray false" "org.virt-manager.virt-manager.console scaling 0" \
    "org.virt-manager.virt-manager.console resize-guest 1" >"$T/values"
resets "one you changed" "$(printf '%s\n' "org.virt-manager.virt-manager.console resize-guest" "org.virt-manager.virt-manager.console scaling" | sort)"
grep -q "Left virt-manager's system-tray as it is (false)" "$T/out" || bad "one you changed: no note"
: >"$T/values"
resets "no desktop session" ""
for path in /org/virt-manager/virt-manager/system-tray /org/virt-manager/virt-manager/console/scaling \
        /org/virt-manager/virt-manager/console/resize-guest; do
    grep -qx "  dconf reset $path" "$T/out" || bad "no desktop session: no 'dconf reset $path'"
done
printf '%s\n' "${SETTINGS[@]}" >"$T/values"
RESET_FAILS=true resets "reset fails" "$(printf '%s\n' "${SETTINGS[@]}" | cut -d' ' -f1,2 | sort)"
[ "$(grep -c '^  dconf reset ' "$T/out")" -eq 3 ] || bad "reset fails: it didn't give the dconf commands"
printf '%s\n' "${SETTINGS[@]}" >"$T/values"
RESET_IGNORED=true resets "reset exits 0 but doesn't take" "$(printf '%s\n' "${SETTINGS[@]}" | cut -d' ' -f1,2 | sort)"
[ "$(grep -c '^  dconf reset ' "$T/out")" -eq 3 ] || bad "reset exits 0 but doesn't take: it didn't give the dconf commands"
# A second run, after the first removed virt-manager and its schema: nothing to reset, and no warning
: >"$T/values"
# dconf read prints the value in $T/dconf ("PATH VALUE" lines), as gsettings prints it
dconf() { [ "$1" = read ] && awk -v p="$2" '$1 == p { print $2 }' "$T/dconf" 2>/dev/null; }
: >"$T/dconf"
SCHEMAS_GONE=true resets "virt-manager gone" ""
[ ! -s "$T/out" ] || bad "virt-manager gone: it printed $(cat "$T/out")"
# unless the first run couldn't reset one: it's still in dconf, and the reminder comes again
echo "/org/virt-manager/virt-manager/system-tray true" >"$T/dconf"
SCHEMAS_GONE=true resets "virt-manager gone, one value left" ""
grep -qx "  dconf reset /org/virt-manager/virt-manager/system-tray" "$T/out" ||
    bad "virt-manager gone, one value left: no reminder: $(cat "$T/out")"
[ "$(grep -c '^  dconf reset ' "$T/out")" -eq 1 ] || bad "virt-manager gone, one value left: reminders for values not there: $(cat "$T/out")"
# A value that isn't prepare-host.sh's is yours: no reminder to reset it
echo "/org/virt-manager/virt-manager/console/scaling 2" >"$T/dconf"
SCHEMAS_GONE=true resets "virt-manager gone, a value of yours" ""
[ ! -s "$T/out" ] || bad "virt-manager gone, a value of yours: it said to reset it: $(cat "$T/out")"
unset -f dconf

# set_virt_manager, copied out: a set that exits 0 but doesn't take counts as failed
fn="$(sed -n '/^set_virt_manager() {$/,/^}$/p' "$PREPARE")"
[ -n "$fn" ] || bad "prepare-host.sh has no set_virt_manager"
eval "$fn"
gsettings() {
    case "$1" in
      set) [ "${SET_IGNORED:-}" = true ] || echo "$4" >"$T/value" ;;
      get) cat "$T/value" ;;
    esac
}
echo false >"$T/value"
set_virt_manager s k true || bad "set_virt_manager: a set that took counts as failed"
echo false >"$T/value"
SET_IGNORED=true set_virt_manager s k true && bad "set_virt_manager: a set that didn't take counts as done"

# --- libvirt's settings and state ---
# libvirt_left, with dpkg -l replaced: only installed packages with virt-manager or libvirt in their name
dpkg() {
    printf '%s\n' "ii  libvirt-clients  12.0  amd64  Programs" "rc  libvirt-daemon  12.0  amd64  Daemon" \
        "ii  gir1.2-libvirt-glib-1.0  5.0  amd64  GObject" "ii  curl  8.0  amd64  Tool" \
        "un  virt-manager  <none>  <none>  (no description)"
}
[ "$(libvirt_left | tr '\n' ' ')" = "libvirt-clients gir1.2-libvirt-glib-1.0 " ] ||
    bad "libvirt_left gave: $(libvirt_left | tr '\n' ' ')"
# /etc/libvirt and /var/lib/libvirt go only in the branch where no libvirt package is left
removal="$(code "$UNPREPARE" | sed -n '/^if \[ -z "\$OTHERS" \]; then$/,/^else$/p')"
[ "$(grep -c 'rm -rf /etc/libvirt' <<< "$removal")" -eq 1 ] || bad "removing /etc/libvirt isn't kept for when no libvirt package is left"
[ "$(code "$UNPREPARE" | grep -c 'rm -rf /etc/libvirt')" -eq 1 ] || bad "unprepare-host.sh removes /etc/libvirt somewhere else too"
if [ "$(code "$UNPREPARE" | grep -c 'remove_all_but_pools /var/lib/libvirt$')" -ne 1 ] ||
        ! grep -q 'remove_all_but_pools /var/lib/libvirt$' <<< "$removal"; then
    bad "removing /var/lib/libvirt isn't kept for when no libvirt package is left"
fi
# Nothing there is removed with rm -rf directly: a drive mounted on a pool folder would stop it
code "$UNPREPARE" | grep -q 'rm -rf /var/lib/libvirt$' && bad "unprepare-host.sh removes /var/lib/libvirt with rm -rf, which stops at a mount point"
grep -q '^OTHERS="$(libvirt_left)"$' <<< "$(code "$UNPREPARE")" || bad "unprepare-host.sh doesn't look for libvirt packages left"

# --- libvirt's default network ---
# Stopped only once the checks that no VM is left have passed, right before apt purge, and started
# again only if apt purge stops
vms_at="$(code "$UNPREPARE" | grep -n '^if \[ -n "\$VMS" \]; then$' | cut -d: -f1)"
stop_at="$(code "$UNPREPARE" | grep -nx 'stop_default_network' | cut -d: -f1)"
if [ "$(code "$UNPREPARE" | grep -c 'stop_default_network$')" -ne 1 ]; then
    bad "unprepare-host.sh doesn't stop the network in exactly one place"
elif [ -z "$vms_at" ] || [ -z "$stop_at" ] || [ -z "$purge_at" ] || [ "$vms_at" -ge "$stop_at" ] || [ "$stop_at" -ge "$purge_at" ]; then
    bad "unprepare-host.sh doesn't stop the network between the VM checks and apt purge"
elif code "$UNPREPARE" | sed -n "$((stop_at + 1)),$((purge_at - 1))p" | grep -qv '^echo '; then
    bad "unprepare-host.sh does more between stopping the network and apt purge"
fi
if [ "$(code "$UNPREPARE" | grep -c 'start_default_network$')" -ne 1 ] ||
    ! code "$UNPREPARE" | sed -n '/^if ! sudo apt purge /,/^fi$/p' | grep -qx '    start_default_network'; then
    bad "unprepare-host.sh doesn't start the network again only when apt purge stops"
fi
code "$UNPREPARE" | grep -qE 'sysctl|/proc/sys' && bad "unprepare-host.sh changes a kernel setting"

# One question, once no VM is left and before it uses sudo or changes anything
ask_at="$(code "$UNPREPARE" | grep -n '^read -r -p ' | cut -d: -f1)"
find_at="$(code "$UNPREPARE" | grep -n 'sudo find "\${IMAGE_DIRS\[@\]}"' | cut -d: -f1)"
if [ "$(code "$UNPREPARE" | grep -c '^read -r -p ')" -ne 1 ] || [ -z "$find_at" ] ||
        [ "$vms_at" -ge "$ask_at" ] || [ "$ask_at" -ge "$find_at" ] || [ "$ask_at" -ge "$reset_at" ]; then
    bad "unprepare-host.sh doesn't ask once, between the VM checks and its first sudo"
fi
code "$UNPREPARE" | grep -q 'out of the libvirt' || bad "unprepare-host.sh's question doesn't say it takes you out of the groups"
code "$UNPREPARE" | grep -q 'usermod -aG kvm' || bad "unprepare-host.sh doesn't say how to get back into the kvm group"

# stop_default_network and start_default_network, copied out and run with virsh and sudo replaced.
# NETS is what net-list prints (the running networks); sudo only notes the command it's given.
for name in stop_default_network start_default_network; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$UNPREPARE")"
    [ -n "$fn" ] || bad "unprepare-host.sh has no $name"
    eval "$fn"
done
virsh() {
    case "$*" in
      "-r -c qemu:///system net-list --name") [ "${LIST_FAILS:-}" != true ] && printf '%s\n\n' "$NETS" ;;
      *) echo "unexpected virsh $*" >>"$T/calls"; return 1 ;;
    esac
}
sudo() { echo "sudo $*" >>"$T/calls"; [ "${SUDO_FAILS:-}" != true ]; }
# network NAME WANT: stop_default_network, then start_default_network, run exactly WANT (lines)
network() {
    : >"$T/calls"
    NET_STOPPED=false
    { stop_default_network; start_default_network; } >"$T/out" 2>&1
    [ "$(cat "$T/calls")" = "$2" ] || bad "$1: ran '$(tr '\n' ';' <"$T/calls")'"
}
NETS=$'other\ndefault'
network "running" "$(printf '%s\n' "sudo virsh -c qemu:///system net-destroy default" \
    "sudo virsh -c qemu:///system net-start default")"
NETS="other"
network "not running" ""
NETS="default"
LIST_FAILS=true network "libvirt doesn't answer" ""
SUDO_FAILS=true network "net-destroy fails" "sudo virsh -c qemu:///system net-destroy default"
grep -q "couldn't stop libvirt's default network" "$T/out" || bad "net-destroy fails: no warning"


# --- libvirt's state goes, and every pool folder stays, by its exact name, hidden ones too ---
eval "$(grep '^LIBVIRT_OWN=' "$UNPREPARE")"
sudo() { "$@"; }
L="$T/libvirt"
mkdir -p "$L/qemu" "$L/dnsmasq" "$L/images" "$L/[i]" "$L/.isos" "$L/..odd" "$L/i"
: >"$L/file"
ln -s "$T" "$L/link"
pool_folders "$L"
remove_all_but_pools "$L"
left="$(cd "$L" && find . -mindepth 1 -maxdepth 1 | LC_ALL=C sort | tr '\n' ' ')"
[ "$left" = "./..odd ./.isos ./[i] ./i ./images " ] || bad "libvirt's own state went, but not just that: left $left"
[ -d "$T" ] || bad "removing a link in /var/lib/libvirt removed what it points to"
# rm failing there (a drive mounted on libvirt's own folder) doesn't stop the rest of the undo
mkdir "$L/qemu"
out="$(set -e; sudo() { return 1; }; remove_all_but_pools "$L" 2>&1; echo went-on)"
[[ "$out" == *"Warning: couldn't remove $L/qemu "*went-on ]] || bad "a failed rm stopped the undo, or didn't name what stayed: $out"
# What an earlier rm left is named in the ending, not in this warning again
mkdir -p "$L/qemu"
out="$(set -e; sudo() { return 1; }; NOT_REMOVED=/etc/libvirt; remove_all_but_pools "$L" 2>&1; echo "left: $NOT_REMOVED")"
[[ "$out" == "Warning: couldn't remove $L/qemu (a drive mounted there?)."*"left: /etc/libvirt $L/qemu" ]] ||
    bad "a second failed rm named the first one's leftovers again: $out"
unset -f sudo

# --- The removal of libvirt's state, run in a folder made here: a failed rm of /etc/libvirt goes on ---
removal_run() {
    local branch
    branch="$(sed -n '/^if \[ -z "\$OTHERS" \]; then$/,/^else$/p' "$UNPREPARE" | sed '$d' |
        sed "s|/etc/libvirt|$T/etc/libvirt|g; s|/var/lib/libvirt|$T/var/lib/libvirt|g")"
    (
        set -euo pipefail
        sudo() { if [ "$*" = "rm -rf $T/etc/libvirt" ]; then return 1; fi; "$@"; }
        OTHERS="" LEFT_FILES="" NOT_REMOVED="" IMAGE_DIRS=()
        eval "$branch
fi"
        echo "left: $NOT_REMOVED"
    ) 2>&1
}
mkdir -p "$T/etc/libvirt" "$T/var/lib/libvirt/qemu"
out="$(removal_run)"
[[ "$out" == *"Warning: couldn't remove all of $T/etc/libvirt."*"left: $T/etc/libvirt" ]] || bad "a failed rm of /etc/libvirt stopped the removal, or wasn't kept: $out"
[ ! -e "$T/var/lib/libvirt" ] || bad "after a failed rm of /etc/libvirt, /var/lib/libvirt wasn't removed"

# --- The ending says what stayed ---
ending() {
    local code
    code="$(sed -n '/^if \[ -z "\$OTHERS" \] && \[ -n "\$NOT_REMOVED" \]; then$/,$p' "$UNPREPARE")"
    OTHERS="" NOT_REMOVED="$1" AUTOREMOVED=true LEFT_FILES="" USER_NAME=me "$BASH" -c "$code"
}
out="$(ending "/etc/libvirt")"
case "$out" in *"Partly done"*"/etc/libvirt is still there"*"Removal finished, but"*) ;; *) bad "the ending with something left: $out" ;; esac
case "$out" in *SUCCESS*|*"Removal complete."*) bad "the ending claims success though /etc/libvirt stayed: $out" ;; esac
out="$(ending "")"
case "$out" in *"SUCCESS: prepare-host.sh's packages and libvirt's settings"*"Removal complete."*) ;; *) bad "the ending with nothing left: $out" ;; esac

[ "$FAILED" -eq 0 ] && echo "host preparation: ok"
exit "$FAILED"
