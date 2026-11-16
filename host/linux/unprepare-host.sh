#!/bin/bash
# Undoes host/linux/prepare-host.sh: resets the virt-manager settings it set, stops libvirt's
# default network, removes Virtual Machine Manager, libvirt and QEMU with their settings (libvirt's
# only once no libvirt package is left), takes you out of the libvirt and kvm groups (even if you
# were in them before), and removes its ~/.xsessionrc block. It leaves IP forwarding, which libvirt
# turns on, as it is. It asks once before it changes anything; apt then lists what it will remove
# and asks again, so read the list. It refuses while any libvirt VM is still defined,
# because removing libvirt deletes /etc/libvirt and /var/lib/libvirt: every VM's definition, and the
# state libvirt keeps for it (UEFI variables, TPM, saved state). Files left in libvirt's image
# folders (images, boot, and any other folder in /var/lib/libvirt that isn't libvirt's own state,
# such as a storage pool you made) are kept and listed: they belong to no VM any more, but they may
# be disk images or ISOs you want.

# e exit immediately if any command fails
# u exit if trying to use uninitialized variable
# x print commands after expansion for debug logging, do not use unless debugging as potential sensitive info leak
# o pipefail - exit on failures inside pipe
set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    echo "Error: run this as your normal user, not as root or with sudo; it asks for your password itself." >&2
    exit 1
fi
USER_NAME="$(id -un)"

# What prepare-host.sh installs and this removes. By name, so a pattern can't catch packages it never
# installed. It keeps xorriso and curl: other programs use them too.
PACKAGES=(virt-manager libvirt-daemon-system qemu-system-x86 qemu-utils)
# The virt-manager settings prepare-host.sh sets with gsettings, as SCHEMA KEY VALUE. They live in
# dconf, not in a file. tests/test-host-prepare.sh keeps this list matching prepare-host.sh's.
SETTINGS=(
    "org.virt-manager.virt-manager system-tray true"
    "org.virt-manager.virt-manager.console scaling 0"
    "org.virt-manager.virt-manager.console resize-guest 1"
)
# reset_settings: puts each of SETTINGS back to its default, but only if it still has the value
# prepare-host.sh gave it, so a change of yours stays. gsettings needs virt-manager's schema, so this
# runs before virt-manager is removed. Like setting them, it needs your user's D-Bus session, which
# an SSH login normally has. gsettings reset exits 0 even when it can't write, so each value is read
# back. If it can't reset one, it prints the dconf command that does it by hand.
reset_settings() {
    local entry schema key value now failed=() schemas listed=true
    schemas="$(gsettings list-schemas 2>/dev/null)" || listed=false
    for entry in "${SETTINGS[@]}"; do
        read -r schema key value <<< "$entry"
        # With virt-manager gone (a second run, after the first removed it), its schema is gone too,
        # and gsettings can't reset it. A value the first run couldn't reset is still in dconf, as
        # prepare-host.sh set it: then the reminder below gives its dconf command again. dconf
        # prints it as gsettings does. Another value is yours, and stays.
        if [ "$listed" = true ] && ! grep -qxF -- "$schema" <<< "$schemas"; then
            if command -v dconf >/dev/null 2>&1 &&
                    [ "$(dconf read "/${schema//./\/}/$key" 2>/dev/null)" = "$value" ]; then
                failed+=("/${schema//./\/}/$key")
            fi
            continue
        fi
        if ! now="$(gsettings get "$schema" "$key" 2>/dev/null)"; then
            failed+=("/${schema//./\/}/$key")
        elif [ "$now" != "$value" ]; then
            echo "Left virt-manager's $key as it is ($now): it isn't what prepare-host.sh set, so it may be yours."
        elif ! gsettings reset "$schema" "$key" 2>/dev/null \
            || [ "$(gsettings get "$schema" "$key" 2>/dev/null)" = "$value" ]; then
            failed+=("/${schema//./\/}/$key")
        fi
    done
    if [ ${#failed[@]} -gt 0 ]; then
        echo "Warning: couldn't reset these virt-manager settings (no D-Bus session?). From a terminal" \
            "on your desktop (dconf-cli):" >&2
        printf '  dconf reset %s\n' "${failed[@]}" >&2
    fi
}
# libvirt_left: the packages still installed with virt-manager or libvirt in their name. While there
# are any, /etc/libvirt and /var/lib/libvirt stay: those packages may be yours, or apt's autoremove
# list, if you kept it, still has libvirt's.
libvirt_left() {
    dpkg -l | awk '/^.i/ && $2 ~ /virt-manager|libvirt/ { print $2 }'
}

# remove_nograb_block FILE: removes the block prepare-host.sh adds to FILE (~/.xsessionrc), only if
# it's there word for word, so nothing of yours goes with it. An edited block stays, with a note. The
# new file replaces the old one in one step, and a symlink stays a symlink. tests/test-host-prepare.sh
# keeps this block matching prepare-host.sh's.
remove_nograb_block() {
    python3 -I - "$1" <<'PY'
import os, shutil, sys, tempfile

BLOCK = b"""
# sandbox-vm (host/linux/prepare-host.sh): the VM's window doesn't grab the keyboard and mouse,
# so a host window in front of it can always be typed in; Alt+Tab and similar keys go to the host,
# not the VM. To undo: delete these lines, then log out and back in.
# More: docs/linux-host.md in sandbox-vm, "Keyboard and mouse grab".
export SPICE_NOGRAB=1
"""
shown, path = sys.argv[1], os.path.realpath(sys.argv[1])
try:
    with open(path, "rb") as f:
        before = f.read()
except FileNotFoundError:
    sys.exit(0)
after = before.replace(BLOCK, b"")
if after != before:
    fd, temp = tempfile.mkstemp(dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(after)
        shutil.copymode(path, temp)
        os.replace(temp, path)
    except BaseException:
        os.unlink(temp)
        raise
    print("Removed prepare-host.sh's lines from " + shown + ": the VM's window grabs the keyboard and mouse again, from the next login.")
if b"SPICE_NOGRAB" in after:
    print("Left SPICE_NOGRAB in " + shown + ": it isn't exactly what prepare-host.sh wrote, so it may be yours. Delete it yourself if you don't want it.")
PY
}

# Lists the defined VMs (running or not), one per line, from libvirt's read-only socket (which
# anyone may use) or, when libvirt doesn't answer, from the definitions it keeps on disk.
# Fails if it can't tell.
defined_vms() {
    local out f
    if command -v virsh >/dev/null 2>&1 && out="$(virsh -r -c qemu:///system list --all --name 2>/dev/null)"; then
        printf '%s\n' "$out" | sed '/^$/d'
        return 0
    fi
    [ -e /etc/libvirt/qemu ] || return 0        # libvirt was never set up here
    if [ ! -r /etc/libvirt/qemu ] || [ ! -x /etc/libvirt/qemu ]; then
        return 1
    fi
    for f in /etc/libvirt/qemu/*.xml; do
        [ ! -e "$f" ] || basename "$f" .xml
    done
}

# libvirt's NAT network "default" has a bridge (virbr0), a dnsmasq and firewall rules. Removing
# libvirt stops its daemon but not the network, which would then stay until a reboot.
# stop_default_network stops it if it's running, and sets NET_STOPPED; start_default_network starts
# it again, if it was stopped. Neither changes IP forwarding, which libvirt turns on: other
# programs may need it.
NET_STOPPED=false
stop_default_network() {
    local nets
    command -v virsh >/dev/null 2>&1 || return 0
    nets="$(virsh -r -c qemu:///system net-list --name 2>/dev/null)" || return 0
    grep -qx default <<< "$nets" || return 0
    echo "Stopping libvirt's default network (virbr0, its dnsmasq and firewall rules)"
    if sudo virsh -c qemu:///system net-destroy default; then
        NET_STOPPED=true
    else
        echo "Warning: couldn't stop libvirt's default network. It stays until a reboot." >&2
    fi
}
start_default_network() {
    [ "$NET_STOPPED" = true ] || return 0
    if sudo virsh -c qemu:///system net-start default; then
        NET_STOPPED=false
    else
        echo "Warning: couldn't start libvirt's default network again. To start it:" \
            "sudo virsh -c qemu:///system net-start default" >&2
    fi
}

if ! VMS="$(defined_vms)"; then
    echo "Error: couldn't find out which VMs libvirt has (it doesn't answer, and /etc/libvirt/qemu can't be read)." >&2
    echo "Removing libvirt deletes every VM's definition, so this stops here. Start libvirt" >&2
    echo "(sudo systemctl start libvirtd.socket) and run this again." >&2
    exit 1
fi
if [ -n "$VMS" ]; then
    echo "Error: these libvirt VMs still exist:" >&2
    printf '%s\n' "$VMS" | sed 's/^/  /' >&2
    echo "Removing libvirt would delete their definitions and the state libvirt keeps for them (UEFI" >&2
    echo "variables, TPM, saved state), so this stops here. Delete them first: ./setup.sh --remove NAME" >&2
    echo "for VMs setup.sh made, Virtual Machine Manager for the others. Then run this again." >&2
    exit 1
fi

# One question before anything changes (apt asks again, with its list)
echo "This removes Virtual Machine Manager, libvirt and QEMU, and takes $USER_NAME out of the libvirt"
echo "and kvm groups. Without the kvm group, other programs that use /dev/kvm (the Android emulator,"
echo "other VMs) work only while you're logged in at this machine's desktop. To add yourself back"
echo "later: sudo usermod -aG kvm $USER_NAME, then log out and back in."
read -r -p "Go on? [y/N] " ANSWER || ANSWER=""
case "$ANSWER" in
    [yY]|[yY][eE][sS]) ;;
    *) echo "Stopped: nothing was changed."; exit 1 ;;
esac

# The check above can't see these: a VM deleted in Virtual Machine Manager with "Delete associated
# storage" unchecked leaves its disk, and images or ISOs may have been put there by hand. The
# folders are root's (mode 0711), so listing them needs sudo.
# libvirt's own state goes. Any other folder in /var/lib/libvirt holds a storage pool's files:
# images and boot are libvirt's default pools, and others are ones you made, such as for ISOs.
# Those are kept while they hold files.
LIBVIRT_OWN=(qemu dnsmasq swtpm lxc libxl sanlock lockd network ch)

# pool_folders DIR: sets IMAGE_DIRS to DIR's folders that aren't libvirt's own state, hidden ones too
pool_folders() {
    local d own name
    IMAGE_DIRS=()
    for d in "$1"/*/ "$1"/.[!.]*/ "$1"/..?*/; do
        d="${d%/}"
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        own=false
        for name in "${LIBVIRT_OWN[@]}"; do
            if [ "${d##*/}" = "$name" ]; then own=true; fi
        done
        [ "$own" = true ] || IMAGE_DIRS+=("$d")
    done
}

# remove_all_but_pools DIR: removes everything in DIR but the folders in IMAGE_DIRS, each matched by
# its exact name, hidden ones too. NOT_REMOVED lists what is still there after a failed rm.
NOT_REMOVED=""
remove_all_but_pools() {
    local e d keep remove=() left=""
    for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ -e "$e" ] || [ -L "$e" ] || continue
        keep=false
        # Empty-safe: on bash before 4.4 (a Mac's, where the tests run it), "${a[@]}" of an empty
        # array is an error under set -u
        for d in ${IMAGE_DIRS[@]+"${IMAGE_DIRS[@]}"}; do
            if [ "$e" = "$d" ]; then keep=true; fi
        done
        [ "$keep" = true ] || remove+=("$e")
    done
    # A drive mounted on one of them: rm empties it, but can't remove the folder. That isn't a reason
    # to stop before the rest of the undo.
    [ ${#remove[@]} -gt 0 ] || return 0
    sudo rm -rf -- "${remove[@]}" && return 0
    for e in "${remove[@]}"; do
        if [ -e "$e" ] || [ -L "$e" ]; then left="${left:+$left }$e"; fi
    done
    echo "Warning: couldn't remove ${left:-all of it} (a drive mounted there?)." >&2
    [ -z "$left" ] || NOT_REMOVED="${NOT_REMOVED:+$NOT_REMOVED }$left"
}

# Unlisted, its pool folders would look like none, and go with the rest
if [ -e /var/lib/libvirt ] && ! { [ -r /var/lib/libvirt ] && [ -x /var/lib/libvirt ]; }; then
    echo "Error: can't list /var/lib/libvirt, which may hold disk images; nothing was removed." >&2
    exit 1
fi
pool_folders /var/lib/libvirt
LEFT_FILES=""
if [ ${#IMAGE_DIRS[@]} -gt 0 ]; then
    if ! LEFT_FILES="$(sudo find "${IMAGE_DIRS[@]}" -mindepth 1 -maxdepth 1)"; then
        echo "Error: couldn't look into ${IMAGE_DIRS[*]}, which may hold disk images; nothing was removed." >&2
        exit 1
    fi
fi

echo "Resetting the virt-manager settings prepare-host.sh set"
reset_settings

# No VM is left to use the network (checked above)
stop_default_network
echo "Removing Virtual Machine Manager and dependencies"
# No -y: apt lists what it will remove, which includes anything that depends on these packages, and
# asks. That list is the safeguard, because this can't tell what was here before prepare-host.sh.
if ! sudo apt purge "${PACKAGES[@]}"; then
    start_default_network
    echo "Stopped: apt didn't finish. If you answered no, nothing was removed (only virt-manager's" \
        "settings above were reset; prepare-host.sh sets them again)." >&2
    exit 1
fi
# This is how the libvirt and QEMU packages they brought in go. Its list can also include unrelated
# packages that were already unused, so it asks too, and answering no keeps them all.
AUTOREMOVED=true
if ! sudo apt autoremove --purge; then
    AUTOREMOVED=false
fi

echo "Removing $USER_NAME from libvirt and kvm groups"
# deluser fails when the user isn't in the group (or the group is gone already); that's fine.
sudo deluser "$USER_NAME" libvirt 2>/dev/null || true
sudo deluser "$USER_NAME" kvm 2>/dev/null || true

OTHERS="$(libvirt_left)"
if [ -z "$OTHERS" ]; then
    echo "Removing libvirt's settings and state (/etc/libvirt, /var/lib/libvirt)"
    # As below: a failed rm (an immutable file, a mount) is named at the end, not a reason to stop
    if ! sudo rm -rf /etc/libvirt; then
        echo "Warning: couldn't remove all of /etc/libvirt." >&2
        NOT_REMOVED="${NOT_REMOVED:+$NOT_REMOVED }/etc/libvirt"
    fi
    # Everything but the pools' folders. Those go too when they're empty: rmdir leaves one that
    # still holds files, or that a drive is mounted on (rm -rf would stop the script there).
    remove_all_but_pools /var/lib/libvirt
    if [ ${#IMAGE_DIRS[@]} -gt 0 ]; then
        sudo rmdir --ignore-fail-on-non-empty -- "${IMAGE_DIRS[@]}" 2>/dev/null || true
        for d in "${IMAGE_DIRS[@]}"; do
            if [ -d "$d" ] && mountpoint -q -- "$d"; then echo "Kept $d: a drive is mounted there."; fi
        done
    fi
    sudo rmdir /var/lib/libvirt 2>/dev/null || true
    if [ -n "$LEFT_FILES" ]; then
        echo "Kept these files in libvirt's image folders: no VM uses them any more, but they may be disk"
        echo "images or ISOs you want. If not, delete them yourself (sudo rm -r /var/lib/libvirt):"
        printf '%s\n' "$LEFT_FILES" | sed 's/^/  /'
    fi
else
    echo "Keeping libvirt's settings and state (/etc/libvirt, /var/lib/libvirt): these packages are"
    echo "still installed, and may use them:"
    printf '%s\n' "$OTHERS" | sed 's/^/  /'
fi
remove_nograb_block ~/.xsessionrc ||
    echo "Warning: couldn't edit ~/.xsessionrc. Delete the sandbox-vm lines from it yourself."

echo "Check cleanup"
STILL_THERE=""
for package in "${PACKAGES[@]}"; do
    case "$(dpkg-query -W -f '${db:Status-Status}' "$package" 2>/dev/null || true)" in
        ""|not-installed) ;;
        *) STILL_THERE="$STILL_THERE $package" ;;
    esac
done

echo "---------------------------------------"
if [ -n "$STILL_THERE" ]; then
    echo "ERROR: Cleanup incomplete. Still installed:$STILL_THERE"
    exit 1
fi
if [ -z "$OTHERS" ] && [ -n "$NOT_REMOVED" ]; then
    echo "Partly done: prepare-host.sh's packages have been removed, but not all of libvirt's settings"
    echo "and state: $NOT_REMOVED is still there (see the warning above)."
elif [ -z "$OTHERS" ]; then
    echo "SUCCESS: prepare-host.sh's packages and libvirt's settings have been removed."
else
    # Not an error: this removes only what prepare-host.sh names, so the others could be yours
    echo "SUCCESS: prepare-host.sh's packages have been removed. libvirt's settings and state were kept,"
    echo "as the libvirt packages listed above are still installed. If they aren't yours, remove them"
    echo "(sudo apt autoremove --purge takes the unused ones), then run this again to remove the rest."
fi
if [ "$AUTOREMOVED" = false ]; then
    echo "You kept apt's list of unused packages. To go through it later: sudo apt autoremove --purge"
fi
echo "---------------------------------------"

echo "---------------------------------------"
if [ -n "$NOT_REMOVED" ]; then
    echo "Removal finished, but some of libvirt's state is still there: $NOT_REMOVED"
else
    echo "Removal complete."
fi
echo "Kept: xorriso and curl (other programs use them too), setup.sh's installer ISO cache"
echo "/var/cache/sandbox-vm and its /etc/osinfo additions; delete those yourself if you like."
echo "Left as it is: IP forwarding (net.ipv4.ip_forward), which libvirt's network turns on for the"
echo "whole host. Other programs may need it. A reboot turns it off, unless something else on the host"
echo "(Docker, say) turns it on."
[ -z "$LEFT_FILES" ] || [ -n "$OTHERS" ] || echo "Kept too: the files listed above in /var/lib/libvirt."
echo "The group change reaches new logins only: log out and back in, or reboot"
echo "('exec su -l $USER_NAME' refreshes just this terminal)."
echo "---------------------------------------"
