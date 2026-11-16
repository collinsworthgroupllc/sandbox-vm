#!/bin/bash
# Sound is on by default, so you can talk to AI apps in the VM, and --no-sound (SOUND=false in a
# config file) leaves the sound card out, from the option down to the VM's definition. USB
# redirection is always left out. verify-vm must get the setting to check the VM against.
#
# Nothing here creates a VM or changes the host. It loads setup.sh's libraries, which only define
# functions, without calling main, and builds virt-install's arguments without running it.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these functions
# shellcheck disable=SC2016,SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/host/linux/virt-install.sh"
SETUP_CMD=./setup.sh
HOST_KIND=linux
die() { echo "die: $*"; exit 3; }

# --- The option and the config file ---
# sound_after ARGS...: SOUND after parsing ARGS; nothing if parsing stopped
sound_after() {
    (
        parse_command_line "$@" >"$T/out" 2>&1 || exit 3
        echo "${SOUND:-unset}"
    )
}
[ "$(sound_after)" = true ] || bad "sound isn't on by default"
[ "$(sound_after --no-sound)" = false ] || bad "--no-sound doesn't turn it off"
printf 'SOUND=false\n' >"$T/off.conf"
[ "$(sound_after --config "$T/off.conf")" = false ] || bad "SOUND=false in a config file doesn't turn it off"
printf 'SOUND=maybe\n' >"$T/bad.conf"
[ -z "$(sound_after --config "$T/bad.conf")" ] || bad "SOUND=maybe wasn't refused"
out="$( (parse_command_line --remove somevm --no-sound && check_option_combinations) 2>&1)"
case "$out" in
    *"--no-sound is for creating a VM"*) ;;
    *) bad "--remove accepts --no-sound" ;;
esac

# --- The VM's definition ---
LINUX_DIR_CREATED=false LINUX_STORAGE_DIR=/nowhere LINUX_TAG=tag LINUX_URI=qemu:///system
VM_NAME=test VM_CPUS=2 VM_RAM_MIB=4096 LINUX_OSINFO=linux VM_DISK_GIB=25 LINUX_NET_ARG=network=default
CLIPBOARD=true LINUX_RENDER_NODE=""

# arg_after FLAG: the value virt-install gets for FLAG; "missing" if it's not given
arg_after() {
    local i
    for ((i = 0; i < ${#LINUX_VI_ARGS[@]}; i++)); do
        if [ "${LINUX_VI_ARGS[i]}" = "$1" ]; then
            echo "${LINUX_VI_ARGS[i + 1]-}"
            return
        fi
    done
    echo missing
}
for SOUND in true false; do
    linux_virt_install_args /nowhere/x.iso
    [ "$(arg_after --redirdev)" = none ] || bad "with SOUND=$SOUND, USB redirection isn't left out"
done
SOUND=true
linux_virt_install_args /nowhere/x.iso
[ "$(arg_after --sound)" = default ] || bad "with sound on, the VM doesn't get virt-install's sound card"
SOUND=false
linux_virt_install_args /nowhere/x.iso
[ "$(arg_after --sound)" = none ] || bad "with --no-sound, the VM still gets a sound card"

# --- The microphone warning names this host's own indicator ---
risk="$(HOST_KIND=linux; mic_risk)"
case "$risk" in *"panel or top bar"*) ;; *) bad "the Linux microphone warning doesn't name the panel: $risk" ;; esac
risk="$(HOST_KIND=mac; mic_risk)"
case "$risk" in *"menu bar"*) ;; *) bad "the Mac microphone warning doesn't name the menu bar: $risk" ;; esac
case "$risk" in *panel*) bad "the Mac microphone warning names Linux's panel: $risk" ;; esac

# --- From setup.sh to the VM, and the Mac ---
grep -q '"SOUND": BOOL' "$REPO_DIR/host/common/render-seed.py" || bad "render-seed.py doesn't check SOUND"
grep -q '("SOUND", s\["SOUND"\])' "$REPO_DIR/host/common/render-seed.py" || bad "render-seed.py doesn't write SOUND to the VM"
grep -q 'setting SOUND "\$SOUND"' "$REPO_DIR/host/common/seed.sh" || bad "seed.sh doesn't pass SOUND on"
grep -q -- '--sound "\$SOUND"' "$REPO_DIR/host/mac/create.sh" || bad "the Mac's plist doesn't get SOUND"
grep -A1 'read_conf "\$VM_CONF"' "$REPO_DIR/vm/verify-vm.sh" | grep -q 'SOUND' || bad "verify-vm doesn't read SOUND"

[ "$FAILED" -eq 0 ] && echo "sound: ok"
exit "$FAILED"
