#!/bin/bash
# Install-time system setup. Runs as root inside the new system (curtin in-target) from user-data's
# late-commands, after install-into-target.sh has put the sandbox's files in place and before the
# first boot: nothing is running (systemctl enable works, starting a service doesn't). Add
# system-wide packages and config here; per-user setup is in firstrun/, which sb-firstrun runs at
# each account's desktop login. The output is also kept in /var/log/sb-system-setup.log.

set -euo pipefail

exec > >(tee -a /var/log/sb-system-setup.log) 2>&1
set -x

LIB_DIR="/usr/local/lib/sandbox-vm"
export DEBIAN_FRONTEND=noninteractive

# --- Packages the sandbox itself needs ---
# xubuntu-desktop has iptables, python3, zenity and spice-vdagent already, and user-data's
# late-commands install curl and git before this runs. They're all listed anyway, so this says
# what's needed.
#   spice-vdagent, x11-utils (xev), x11-xserver-utils (xrandr): desktop auto-resize (auto-resize.sh)
#   bubblewrap, socat: the agents' sandboxes (opt-in: --claude, --codex, --grok) isolate their
#     commands with bubblewrap; Claude Code's also relays network traffic with socat
#   iptables, python3, curl: sb-agent's firewall (agent-net, netrule.py, public IP detection)
#   zenity: the firewall notice at sb-admin's login (agent-net popup)
#   nginx: the LLM proxy (llm-proxy)
apt-get install -y spice-vdagent x11-utils x11-xserver-utils bubblewrap socat git curl iptables \
    zenity python3 nginx

# --- What the full desktop brings that this VM shouldn't have ---
# whoopsie sends crash reports to Canonical, and a crash in this VM can hold secrets from memory.
# apport saves a crash's core dump to /var/crash, even for the LLM proxy, whose dump would hold the
# API keys: the kernel pipes dumps to it, and the proxy's LimitCORE=0 doesn't apply to a pipe.
# Thunderbird's apt package only stands in for its snap, and snapd doesn't run during the install, so
# sb-admin's first login removes the snap.
apt-get purge -y thunderbird whoopsie apport apport-gtk

# --- AppArmor: let bubblewrap set up user namespaces ---
# Ubuntu's AppArmor blocks unprivileged user namespaces, which bubblewrap needs, except for programs
# whose profile allows them. Ubuntu 26.04 ships one for bwrap, /etc/apparmor.d/bwrap-userns-restrict,
# but it takes every capability away from what bwrap runs, which breaks Claude Code's sandbox
# (it nests a user namespace: anthropics/claude-code#87680). Its profile is called bwrap, like ours
# below, so with both installed which one gets loaded varies from boot to boot. So the shipped one
# is turned off (a link in disable/ is AppArmor's way to do that, and it keeps working after an
# apparmor package update) and ours is used. It runs bwrap unconfined, so bwrap and everything it
# runs can set up user namespaces: the agents' sandboxes need that, and verify-vm checks it. The
# cost: anything sb-agent runs can get them through bwrap, so Ubuntu's restriction doesn't hold for
# sb-agent, and a kernel bug reached that way could give it root in the VM, where it could turn its
# firewall off (docs/how-it-works.md, "AppArmor and bubblewrap"). VS Code is covered by Ubuntu's own
# profile for it (/etc/apparmor.d/code).
mkdir -p /etc/apparmor.d/disable
ln -sf /etc/apparmor.d/bwrap-userns-restrict /etc/apparmor.d/disable/bwrap-userns-restrict
# Loaded at boot
cat > /etc/apparmor.d/bwrap <<'EOF'
# Written by the sandbox VM's system-setup.sh (it turns off bwrap-userns-restrict: see there).
abi <abi/4.0>,
include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
  include if exists <local/bwrap>
}
EOF

# --- su: only for root and the sudo group (sb-admin), never for sb-agent ---
# Both accounts start with the published password "changeme", expired, and su lets whoever runs it
# choose a new password for an account whose password has expired. Open to everyone, su would let
# anything running as sb-agent take over sb-admin (and so root, and the firewall) until sb-admin
# has logged in and changed its password, and guess that password at will afterwards.
# Ubuntu has two su programs: util-linux's /usr/bin/su, and sudo-rs's /usr/lib/cargo/bin/su (also
# /usr/bin/su-rs), which ubuntu-minimal depends on. Both are setuid root, and anyone can run them.
# Each is made root:sudo 4750 with dpkg-statoverride (dpkg keeps that through upgrades, with no
# config file to drift, and sudo-rs's postinst respects it), so sb-agent can't even start either;
# nothing in the sandbox needs it to.
dpkg-statoverride --update --force-statoverride-add --add root sudo 4750 /usr/bin/su
if [ -e /usr/lib/cargo/bin/su ]; then
    dpkg-statoverride --update --force-statoverride-add --add root sudo 4750 /usr/lib/cargo/bin/su
fi
# Other copies of su can still run. The core24 snap carries its own setuid-root su, and snapd mounts
# snaps without nosuid. Those copies read this VM's /etc/pam.d/su. So a pam_wheel line there refuses
# su to anyone outside the sudo group, before the password prompt. use_uid checks who runs su, not
# who logged in on the terminal. root passes first (pam_rootok), and a UID with no name is refused.
# The file belongs to util-linux. If an update ever changes it, apt asks which version to keep, and
# unattended-upgrades holds util-linux back until you choose. verify-vm checks the line
# (SU_PAM_LINE there).
# lock_su_pam FILE: adds the line after pam_rootok, once
lock_su_pam() {
    local line='auth       requisite  pam_wheel.so use_uid group=sudo'
    if ! grep -qxF "$line" "$1"; then
        sed -i "/^auth[[:space:]]\+sufficient[[:space:]]\+pam_rootok\.so/a $line" "$1"
    fi
    grep -qxF "$line" "$1" || { echo "Couldn't add the pam_wheel line to $1" >&2; return 1; }
}
lock_su_pam /etc/pam.d/su

# --- polkit: sb-agent can never authenticate as an administrator, or use udisks ---
# Desktop actions that need an administrator (polkit's auth_admin: pkexec, systemd-run as root,
# package installs from a GUI, ...) ask for an administrator's password, which by default is
# sb-admin's. Outside the sudo group, the only administrator is root, which has no password on
# Ubuntu, so that prompt can't succeed: an agent can't use sb-admin's password, whether it's still
# changeme or guessed later. The rule is keyed on the sudo group, not on the name sb-agent. A
# rootless container's UIDs (from /etc/subuid) have no name and no groups, so a rule on the name
# would miss them. Rules files load in name order and the first admin rule that answers wins, so
# this one comes before Ubuntu's 49-ubuntu-admin.rules and 50-default.rules.
# The same file refuses every udisks action outside the sudo group. udisks lets the active desktop
# session set up loop devices and mount them with no prompt at all, so code in sb-agent's session
# could have the root daemon mount a filesystem image it made, and the kernel parse it.
# mkdir, not install -d -m: Ubuntu ships rules.d as root:polkitd 0750; keep that
mkdir -p /etc/polkit-1/rules.d
cat > /etc/polkit-1/rules.d/10-sb-agent-no-admin.rules <<'EOF'
// Written by system-setup.sh: only the sudo group can authenticate as an administrator. For anyone
// else, such as sb-agent and its rootless containers' UIDs, it takes root, which has no password.
polkit.addAdminRule(function(action, subject) {
    if (!subject.isInGroup("sudo")) {
        return ["unix-user:root"];
    }
    return null;
});
// Nor can anyone else use udisks (loop devices, mounting, formatting), which the active desktop
// session gets with no prompt
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.udisks2.") === 0 && !subject.isInGroup("sudo")) {
        return polkit.Result.NO;
    }
    return polkit.Result.NOT_HANDLED;
});
EOF
chmod 0644 /etc/polkit-1/rules.d/10-sb-agent-no-admin.rules

# --- No joystick device: QEMU's pointer shows as one, which every account can read ---
# The tablet that carries the viewer's pointer also appears as /dev/input/js0, mode 0664: sb-agent
# could follow the pointer and the clicks while sb-admin's desktop is in front. Nothing here uses a
# joystick, so its driver isn't loaded. The desktop reads the pointer from its event device.
cat > /etc/modprobe.d/sb-no-joystick.conf <<'EOF'
# Written by system-setup.sh: QEMU's pointer also shows as a joystick, which any account can read.
blacklist joydev
EOF

# --- Sleep: off for the whole VM ---
# A suspended VM (s2idle) freezes in the viewer: nothing in it wakes it, not the keyboard, the mouse
# or the network, so it has to be forced off. screensave.sh turns off xfce4-power-manager's idle
# suspend, but any account's session or the login screen could still ask. With every sleep mode
# disallowed, logind reports that the VM can't sleep and refuses to.
mkdir -p /etc/systemd/sleep.conf.d
cat > /etc/systemd/sleep.conf.d/10-sb-no-sleep.conf <<'EOF'
# Written by system-setup.sh: nothing can wake a suspended VM, so it never sleeps.
[Sleep]
AllowSuspend=no
AllowHibernation=no
AllowSuspendThenHibernate=no
AllowHybridSleep=no
EOF

# --- The login screen never blanks either ---
# screensave.sh turns blanking off at each login, but the login screen's X server blanks after 10
# minutes, and then only Esc wakes it in the viewer. The host's own screen lock protects the VM's
# window. -s 0 turns off the X screensaver and -dpms its power saving, for every X server LightDM
# starts.
mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-sb-no-blank.conf <<'EOF'
# Written by system-setup.sh: the screen never blanks, at the login screen too.
[Seat:*]
xserver-command=X -s 0 -dpms
EOF

# --- SSH: the host's way in (key-only: install-into-target.sh's sshd drop-in) ---
# openssh-server enables its socket when it's installed; make sure, since the host has no other way
# in for git or file copies. Not worth failing the install over: the desktop still works.
if ! systemctl enable ssh.socket; then
    echo "Warning: couldn't enable ssh.socket; in the VM, as sb-admin: sudo systemctl enable --now ssh.socket"
fi

# --- sb-agent's firewall, on from the first boot ---
# agent-net install writes the files that keep the rules in force (docs/firewall.md, "Files and
# logs", lists them) and turns off the services that would reach the LAN for sb-agent. Its units are
# enabled, not started (nothing runs here).
/usr/local/bin/agent-net install

# --- LLM proxy: holds API keys and a Claude plan's token, which sb-agent's AI tools use and it can't read ---
# Its own account and key folder, with Ubuntu's nginx service masked. It does nothing until sb-admin
# gives it a key (docs/llm-proxy.md).
/usr/local/bin/llm-proxy install

# --- Window borders wider, so they're easier to grab ---
# Xubuntu's window theme, Greybird, has 1-pixel borders. This one is Greybird with 4-pixel side and
# bottom borders: Greybird-accessibility's 3-pixel ones (whose title bar and buttons are also
# bigger) with their fill one pixel wider. The rest are links to Greybird, so a theme update reaches
# them. screensave.sh switches each account from Greybird to it at login.
BORDER_THEME=/usr/local/share/themes/Greybird-4px-border/xfwm4
if [ -d /usr/share/themes/Greybird/xfwm4 ] && [ -d /usr/share/themes/Greybird-accessibility/xfwm4 ]; then
    mkdir -p "$BORDER_THEME"
    for file in /usr/share/themes/Greybird/xfwm4/*; do
        case "$(basename "$file")" in
            left-*|right-*|bottom-*) ;;
            *) ln -sfn "$file" "$BORDER_THEME/" ;;
        esac
    done
    # Each border image's outer pixel is the dark edge line and the next one is fill: repeat that one
    python3 -I - /usr/share/themes/Greybird-accessibility/xfwm4 "$BORDER_THEME" <<'PY'
import os, re, sys
src, dst = sys.argv[1:3]
for name in os.listdir(src):
    if not re.match(r"(left|right|bottom)-.*\.xpm$", name):
        continue
    with open(os.path.join(src, name)) as f:
        strings = re.findall(r'"([^"]*)"', f.read())
    w, h, ncolors, cpp = map(int, strings[0].split()[:4])
    colors, rows = strings[1:1 + ncolors], strings[1 + ncolors:1 + ncolors + h]
    pixels = [[r[i:i + cpp] for i in range(0, w * cpp, cpp)] for r in rows]
    if name.startswith(("left-", "bottom-left-")):
        pixels = [p[:2] + p[1:] for p in pixels]
    elif name.startswith(("right-", "bottom-right-")):
        pixels = [p[:-1] + p[-2:] for p in pixels]
    if name.startswith("bottom-"):
        pixels = pixels[:-1] + pixels[-2:]
    lines = ["%d %d %d %d" % (len(pixels[0]), len(pixels), ncolors, cpp)] + colors
    lines += ["".join(p) for p in pixels]
    with open(os.path.join(dst, name), "w") as f:
        f.write("/* XPM */\nstatic char * border_xpm[] = {\n%s};\n"
                % ",\n".join('"%s"' % line for line in lines))
PY
else
    echo "Warning: no Greybird window theme, so the window borders stay as they are"
fi

# --- Developer tools (apt packages, and the AI apps for sb-agent; rerun later with sudo) ---
"$LIB_DIR/dev-tools-system.sh"
