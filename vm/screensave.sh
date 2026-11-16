#!/bin/bash
# Turns off the screensaver, the lock screen and screen blanking for the account that runs it, and
# system sleep when idle, so the VM's desktop stays as you left it in the viewer window. The host's
# own screen lock still protects the session. Also hides the desktop's Home and Trash icons, and
# widens the window borders (system-setup.sh's Greybird-4px-border theme) while the window theme is
# Xubuntu's Greybird.
# Started at every desktop login for every user by /etc/xdg/autostart/sb-screensave.desktop.
# Safe to rerun by hand: /usr/local/lib/sandbox-vm/screensave.sh

set -euo pipefail

# xfconf-query talks to the desktop session's settings daemon over its D-Bus session bus
if [ -z "${DISPLAY:-}" ] || ! command -v xfconf-query >/dev/null; then
    echo "Error: run this in a terminal on the VM's Xfce desktop (no desktop session found)."
    exit 1
fi

echo "Disabling Xfce Screensaver..."
xfconf-query -c xfce4-screensaver -p /saver/enabled -n -t bool -s false
xfconf-query -c xfce4-screensaver -p /saver/idle-activation/enabled -n -t bool -s false
xfconf-query -c xfce4-screensaver -p /lock/enabled -n -t bool -s false

echo "Configuring Power Manager..."
# 0 is "never" in xfce4-power-manager 4.20 (14, the old "never", now suspends after 14 minutes). The
# VM can't sleep anyway (system-setup.sh's sleep.conf.d drop-in), but a refused suspend pops up a
# "Sleep verb 'suspend' is disabled by config" error, so don't ask
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/inactivity-on-ac -n -t int -s 0
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/lock-screen-suspend-hibernate -n -t bool -s false
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-enabled -n -t bool -s false
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/blank-on-ac -n -t int -s 0
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-on-ac-sleep -n -t int -s 0
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-on-ac-off -n -t int -s 0

echo "Hiding the Home and Trash desktop icons..."
xfconf-query -c xfce4-desktop -p /desktop-icons/file-icons/show-home -n -t bool -s false
xfconf-query -c xfce4-desktop -p /desktop-icons/file-icons/show-trash -n -t bool -s false

case "$(xfconf-query -c xfwm4 -p /general/theme 2>/dev/null)" in
  Greybird)
    if [ -d /usr/local/share/themes/Greybird-4px-border/xfwm4 ]; then
        echo "Widening the window borders..."
        xfconf-query -c xfwm4 -p /general/theme -n -t string -s Greybird-4px-border
    fi ;;
esac

echo "Settings applied for $(id -un). If the settings windows don't show them, run:"
echo "  xfce4-power-manager --restart"
