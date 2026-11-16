# shellcheck shell=bash
# What setup.sh and sandbox-git have to agree on. host/common.sh and sandbox-git source this.

# The characters listed out, as a range such as A-Z can depend on the locale
DIGIT='0123456789'
ALNUM="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz$DIGIT"
# A VM name is also a file or folder name (UTM's <name>.utm, Linux's storage folder) and, lowercased,
# the VM's hostname: so no spaces, and it starts with a letter or digit.
NAME_RE="^[$ALNUM][$ALNUM._-]{0,62}\$"
# setup.sh creates this for VMs whose host has no key in ~/.ssh/id_*.pub, and sandbox-git offers it
# when it exists
SANDBOX_KEY="$HOME/.ssh/sandbox-vm_ed25519"

# vm_ssh_options: sets SSH_OPTS, the settings for every connection to a VM: no agent, X11 or port
# forwarding, no reusing a shared (possibly forwarding) connection, no LocalCommand or RemoteCommand
# from ~/.ssh/config, no passwords typed into whatever answers, and the VM's host key recorded on
# first use.
vm_ssh_options() {
    local o
    SSH_OPTS=(-o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes
              -o ControlMaster=no -o ControlPath=none -o PermitLocalCommand=no
              -o RemoteCommand=none
              -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
              -o StrictHostKeyChecking=accept-new)
    # Only these keys are offered, not everything in ssh-agent (IdentitiesOnly): this key and the
    # id_* keys setup.sh also installs (find_ssh_keys in host/common/seed.sh). A key with no private
    # key file here (on a hardware token, or in a password manager's agent) is named by its .pub
    # file, which picks it out of ssh-agent.
    if [ -f "$SANDBOX_KEY" ]; then
        SSH_OPTS+=(-i "$SANDBOX_KEY")
    fi
    for o in "$HOME"/.ssh/id_*.pub; do
        [ -f "$o" ] || continue
        case "$o" in *-cert.pub) continue ;; esac
        if [ -f "${o%.pub}" ]; then SSH_OPTS+=(-i "${o%.pub}"); else SSH_OPTS+=(-i "$o"); fi
    done
    SSH_OPTS+=(-o IdentitiesOnly=yes)
}
