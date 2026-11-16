#!/bin/bash
# --no-3d (GPU_ACCEL=false in a config file) must turn 3D acceleration off from the option down to
# the VM's definition, and verify-vm must accept that as a choice.
#
# Nothing here creates a VM or changes the host. It loads setup.sh's libraries, which only define
# functions, without calling main, and builds virt-install's arguments without running it. verify-vm
# belongs in the VM, so its display check is copied out and run with its helpers replaced.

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
# accel_after ARGS...: GPU_ACCEL after parsing ARGS; nothing if parsing stopped
accel_after() {
    (
        parse_command_line "$@" >"$T/out" 2>&1 || exit 3
        echo "${GPU_ACCEL:-unset}"
    )
}
[ "$(accel_after)" = true ] || bad "3D acceleration isn't on by default"
[ "$(accel_after --no-3d)" = false ] || bad "--no-3d doesn't turn it off"
printf 'GPU_ACCEL=false\n' >"$T/off.conf"
[ "$(accel_after --config "$T/off.conf")" = false ] || bad "GPU_ACCEL=false in a config file doesn't turn it off"
printf 'GPU_ACCEL=maybe\n' >"$T/bad.conf"
[ -z "$(accel_after --config "$T/bad.conf")" ] || bad "GPU_ACCEL=maybe wasn't refused"
out="$( (parse_command_line --remove somevm --no-3d && check_option_combinations) 2>&1)"
case "$out" in
    *"--no-3d is for creating a VM"*) ;;
    *) bad "--remove accepts --no-3d" ;;
esac

# --- The VM's definition ---
GPU_ACCEL=false
linux_pick_render_node
[ -z "$LINUX_RENDER_NODE" ] || bad "--no-3d still picks a GPU"

LINUX_DIR_CREATED=false LINUX_STORAGE_DIR=/nowhere LINUX_TAG=tag LINUX_URI=qemu:///system
VM_NAME=test VM_CPUS=2 VM_RAM_MIB=4096 LINUX_OSINFO=linux VM_DISK_GIB=25 LINUX_NET_ARG=network=default
CLIPBOARD=true

LINUX_RENDER_NODE=""
linux_virt_install_args /nowhere/x.iso
case " ${LINUX_VI_ARGS[*]} " in
    *"virtio,accel3d=no"*) ;;
    *) bad "without a GPU picked, the VM's video isn't accel3d=no" ;;
esac
case " ${LINUX_VI_ARGS[*]} " in
    *gl.enable*) bad "without a GPU picked, the display still asks for OpenGL" ;;
esac
LINUX_RENDER_NODE=/dev/dri/renderD128
linux_virt_install_args /nowhere/x.iso
case " ${LINUX_VI_ARGS[*]} " in
    *gl.enable=yes*"virtio,accel3d=yes"*) ;;
    *) bad "with a GPU picked, 3D acceleration isn't on" ;;
esac

# --- From setup.sh to the VM ---
grep -q '"GPU_ACCEL": BOOL' "$REPO_DIR/host/common/render-seed.py" || bad "render-seed.py doesn't check GPU_ACCEL"
grep -q '("GPU_ACCEL", s\["GPU_ACCEL"\])' "$REPO_DIR/host/common/render-seed.py" || bad "render-seed.py doesn't write GPU_ACCEL to the VM"
grep -q 'setting GPU_ACCEL "\$GPU_ACCEL"' "$REPO_DIR/host/common/seed.sh" || bad "seed.sh doesn't pass GPU_ACCEL on"
grep -A1 'read_conf "\$VM_CONF"' "$REPO_DIR/vm/verify-vm.sh" | grep -q 'GPU_ACCEL' || bad "verify-vm doesn't read GPU_ACCEL"

# --- verify-vm ---
fn="$(sed -n -e '/^desktop_on_screen() {$/,/^}$/p' -e '/^check_3d() {$/,/^}$/p' -e '/^no_3d_fix() {$/,/^}$/p' \
    -e '/^check_display() {$/,/^}$/p' "$REPO_DIR/vm/verify-vm.sh")"
[ -n "$fn" ] || bad "couldn't find verify-vm's display check"

mkdir "$T/bin"
cat >"$T/bin/glxinfo" <<'EOF_GLXINFO'
#!/bin/sh
touch "$RAN"
echo "OpenGL renderer string: $RENDERER"
EOF_GLXINFO
chmod +x "$T/bin/glxinfo"
export RAN="$T/glxinfo-ran" RENDERER=""
TIMED_OUT=""

# display PLATFORM GPU_ACCEL RENDERER [ON_SCREEN]: what verify-vm's display check says about 3D
# acceleration. Every helper it calls is replaced here, and check doesn't run the commands it's given.
display() {
    (
        HOST_PLATFORM="$1" GPU_ACCEL="$2" RENDERER="$3" DISPLAY=:0 ME=test ON_SCREEN="${4:-yes}"
        PATH="$T/bin:$PATH"
        section() { :; }
        check() { :; }
        pass() { echo "PASS: $*"; }
        warn() { echo "WARN: $*"; }
        skip() { echo "SKIP: $*"; }
        fail() { echo "FAIL: $*"; }
        loginctl() { if [ "$1" = show-user ]; then echo 2; else echo "$ON_SCREEN"; fi; }
        # macOS has no timeout command. With TIMED_OUT set, it logs what it was given and gives up.
        timeout() {
            if [ -n "$TIMED_OUT" ]; then echo "$*" >"$TIMED_OUT"; return 124; fi
            shift; "$@"
        }
        eval "$fn"
        check_display
    )
}
case "$(display linux true 'virgl (Mesa Intel)')" in
    PASS:*) ;;
    *) bad "verify-vm: virgl isn't a pass" ;;
esac
case "$(display linux true llvmpipe)" in
    WARN:*) ;;
    *) bad "verify-vm: 3D that should be on and isn't, isn't a warning" ;;
esac
case "$(display linux false llvmpipe)" in
    SKIP:*--no-3d*) ;;
    *) bad "verify-vm: --no-3d isn't accepted as a choice" ;;
esac
case "$(display linux false 'virgl (Mesa Intel)')" in
    FAIL:*--no-3d*) ;;
    *) bad "verify-vm: 3D acceleration in a VM created with --no-3d isn't a failure" ;;
esac
case "$(display mac true llvmpipe)" in
    SKIP:*) ;;
    *) bad "verify-vm: a Mac VM's software rendering isn't a skip" ;;
esac
# --no-3d with no desktop: the virtio display card's first feature bit, VIRGL
fn_virgl="$(sed -n '/^virgl_on() {$/,/^}$/p' "$REPO_DIR/vm/verify-vm.sh")"
[ -n "$fn_virgl" ] || bad "verify-vm has no virgl_on"
eval "$fn_virgl"
VIRTIO_DEVICES="$T/virtio"
mkdir -p "$VIRTIO_DEVICES/virtio0" "$VIRTIO_DEVICES/virtio1"
echo 0x0001 >"$VIRTIO_DEVICES/virtio0/device"; echo 11100101 >"$VIRTIO_DEVICES/virtio0/features"
echo 0x0010 >"$VIRTIO_DEVICES/virtio1/device"; echo 11001000 >"$VIRTIO_DEVICES/virtio1/features"
virgl_on || bad "verify-vm doesn't see 3D acceleration from the display card's VIRGL bit"
echo 01001000 >"$VIRTIO_DEVICES/virtio1/features"
if virgl_on; then bad "verify-vm sees 3D acceleration on a display card without the VIRGL bit"; fi
unset VIRTIO_DEVICES
# Only one account's desktop can be on the VM's screen, and glxinfo never returns from the other
rm -f "$RAN"
case "$(display linux true 'virgl (Mesa Intel)' no)" in
    SKIP:*"isn't the one on the VM's screen"*) ;;
    *) bad "verify-vm: a desktop that's off the screen isn't a skip" ;;
esac
[ ! -e "$RAN" ] || bad "verify-vm ran glxinfo in a desktop that's off the screen"
TIMED_OUT="$T/timed-out"
case "$(display linux true 'virgl (Mesa Intel)')" in
    FAIL:*) ;;
    *) bad "verify-vm doesn't give up on a glxinfo that hangs" ;;
esac
grep -q '^[0-9][0-9]* glxinfo' "$TIMED_OUT" 2>/dev/null || bad "verify-vm doesn't run glxinfo under timeout"
TIMED_OUT=""

[ "$FAILED" -eq 0 ] && echo "--no-3d: ok"
exit "$FAILED"
