#!/bin/bash
# Resizes the desktop to fit the VM viewer window (virt-manager's "Auto resize VM with window", or
# UTM's window). spice-vdagent tells the viewer the VM can resize; the viewer then passes the window
# size to the VM's virtio-gpu display as a new preferred mode, but Xfce 4.20 doesn't switch to it.
# This waits for X11 RandR events and applies the preferred mode with xrandr. It uses effectively
# 0% CPU while waiting.
# Started at every desktop login for every user by /etc/xdg/autostart/sb-auto-resize.desktop
# (installed as /usr/local/lib/sandbox-vm/auto-resize.sh). Needs xrandr (x11-xserver-utils), xev
# (x11-utils) and spice-vdagent, from system-setup.sh.

# The virtio-gpu output is usually Virtual-1; look it up in case the name differs
output() {
    xrandr | awk '/ connected/ {print $1; exit}'
}

# The screen size, e.g. "1920 x 1080"
screen_size() {
    xrandr | sed -n 's/.*current \([0-9]* x [0-9]*\).*/\1/p'
}

# spice-vdagent moves the pointer on a virtual tablet sized to the screen when it started, so
# after a resize the pointer lands off target, more so toward the bottom right. Restart it with
# the new size. It forks to the background itself.
restart_vdagent() {
    pkill -u "$USER" -x spice-vdagent
    spice-vdagent
}

resize() {
    local before
    before=$(screen_size)
    xrandr --output "$(output)" --auto
    if [ "$(screen_size)" != "$before" ]; then
        restart_vdagent
    fi
}

for cmd in xrandr xev; do
    if ! command -v "$cmd" >/dev/null; then
        echo "auto-resize: '$cmd' not found, so the desktop won't follow the window size." \
            "As sb-admin, run: sudo apt install x11-utils x11-xserver-utils" >&2
        exit 1
    fi
done

resize

xev -root -event randr | grep --line-buffered "XRROutputChangeNotifyEvent" | while read -r _; do
    resize
done
