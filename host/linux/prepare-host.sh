#!/bin/bash
# Prepares this Ubuntu/Xubuntu host for setup.sh, once: installs KVM/libvirt, Virtual Machine
# Manager and the tools setup.sh uses, and adds you to the libvirt and kvm groups. Log out and back
# in afterwards, so the new groups reach your programs.

# e exit immediately if any command fails
# u exit if trying to use uninitialized variable
# x print commands after expansion for debug logging, do not use unless debugging as potential sensitive info leak
# o pipefail - exit on failures inside pipe
set -euo pipefail

# It adds the user running it to the groups, so that must be you, not root.
if [ "$(id -u)" -eq 0 ]; then
    echo "Error: run this as your normal user, not as root or with sudo; it asks for your password itself." >&2
    exit 1
fi
USER_NAME="$(id -un)"

# Only the package lists: upgrading or cleaning up the rest of your system isn't this script's job,
# and apt install below brings whatever newer versions these packages need.
echo "Updating apt's package lists..."
sudo apt update

# virt-manager brings virt-install and virsh, but only recommends the libvirt daemon and QEMU, and
# QEMU only recommends qemu-img (qemu-utils: libvirt needs it for the VM's qcow2 disk) and its SPICE
# and OpenGL modules (the VM's display), virt-manager its SPICE viewer. --install-recommends installs
# those even on a host set to skip recommended packages, so every host gets what a default one does.
# qemu-utils is named too, because apt doesn't add what an already installed package recommends,
# and setup.sh checks for qemu-img. setup.sh also needs xorriso (it builds the VM's seed disc) and
# curl (downloads).
echo "Installing Virtual Machine Manager, libvirt, QEMU/KVM, xorriso and curl..."
sudo apt install -y --install-recommends virt-manager libvirt-daemon-system qemu-system-x86 qemu-utils xorriso curl

echo "Adding $USER_NAME to libvirt and kvm groups..."
sudo usermod -aG libvirt "$USER_NAME"
sudo usermod -aG kvm "$USER_NAME"

# These need your user's D-Bus session. An SSH login normally has one. Without one (in a cron job,
# say) they fail, and virt-manager keeps its defaults. gsettings set still exits 0 then, so each
# value is read back.
# set_virt_manager SCHEMA KEY VALUE: sets one of virt-manager's settings and checks it took
set_virt_manager() {
    gsettings set "$1" "$2" "$3" && [ "$(gsettings get "$1" "$2")" = "$3" ]
}
echo "Configuring virt-manager preferences..."
if set_virt_manager org.virt-manager.virt-manager system-tray true \
    && set_virt_manager org.virt-manager.virt-manager.console scaling 0 \
    && set_virt_manager org.virt-manager.virt-manager.console resize-guest 1; then
    :
else
    echo "Warning: couldn't set virt-manager's preferences (no D-Bus session?). In a VM's window," \
        "turn on View → Scale Display → Auto resize VM with window yourself." >&2
fi

# The SPICE display (virt-manager, virt-viewer) grabs the keyboard and mouse while the VM's window
# has focus. On Xubuntu 26.04 it can keep them after a host window comes in front, so that window
# can't be typed in. SPICE_NOGRAB=1 turns the grab off; keys like Alt+Tab then go to the host, not
# the VM. ~/.xsessionrc sets it for X11 desktop sessions, from the next login. Undo and redo:
# docs/linux-host.md, "Keyboard and mouse grab".
if ! grep -qsx 'export SPICE_NOGRAB=1' ~/.xsessionrc; then
    echo "Turning off the VM window's keyboard and mouse grab in X11 sessions (SPICE_NOGRAB=1 in ~/.xsessionrc), from the next login."
    echo "  Host windows in front of the VM's can then always be typed in; Alt+Tab and similar keys go to the host, not the VM."
    echo "  To undo: delete those lines from ~/.xsessionrc and log in again. More: docs/linux-host.md, \"Keyboard and mouse grab\"."
    cat >> ~/.xsessionrc <<'XSESSIONRC'

# sandbox-vm (host/linux/prepare-host.sh): the VM's window doesn't grab the keyboard and mouse,
# so a host window in front of it can always be typed in; Alt+Tab and similar keys go to the host,
# not the VM. To undo: delete these lines, then log out and back in.
# More: docs/linux-host.md in sandbox-vm, "Keyboard and mouse grab".
export SPICE_NOGRAB=1
XSESSIONRC
fi

echo "Virt-manager install and configuration complete."
echo "Logout/login or reboot to finalize system-wide permissions."
