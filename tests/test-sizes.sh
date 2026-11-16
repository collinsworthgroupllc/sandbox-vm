#!/bin/bash
# Sizes shown in GiB all come out the same way, and the backends share their sizing defaults.
#
# Loads setup.sh's libraries, which only define functions, without calling main.

# The libraries, which ShellCheck doesn't follow here, read these variables
# shellcheck disable=SC2034

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
set +e

# shows WANT COMMAND...: COMMAND must print WANT
shows() {
    local want="$1" got
    shift
    got="$("$@" 2>&1)"
    [ "$got" = "$want" ] || bad "$*: got '$got', wanted '$want'"
}

# --- One way to show GiB: rounded down, so a limit is never shown above what it really is ---
shows "1 GiB" fmt_gib 1024
shows "16 GiB" fmt_gib 16384
shows "0 GiB" fmt_gib 0
shows "1.9 GiB" fmt_gib 2047
shows "51.4 GiB" fmt_gib 52731
shows "60.2 GiB" fmt_gib 61686

# The same size is the same text, whichever unit it starts in. These used to differ.
shows "51.4 GiB" fmt_kib $(( 52731 * 1024 ))
shows "51.4 GiB" fmt_bytes $(( 52731 * 1048576 ))
shows "1.9 GiB" fmt_kib $(( 2047 * 1024 ))
shows "1.9 GiB" fmt_bytes $(( 2047 * 1048576 ))
shows "80 GiB" fmt_bytes 85899345920
shows "32 GiB" fmt_kib 33554432
shows "0 GiB" fmt_bytes 0
shows "0 GiB" fmt_kib ""

# More than a 32-bit number can hold
shows "4096 GiB" fmt_bytes 4398046511104

# Nothing has a rounding of its own
if grep -rnE '^[a-z_]*fmt_[a-z]*\(\)' "$REPO_DIR/host/linux" "$REPO_DIR/host/mac"; then
    bad "a backend has its own size formatter"
fi

# --- The defaults: 3/4 of the CPUs, 1/2 of the memory in whole GiB ---
# defaults CPUS RAM_MIB WANT_CPUS WANT_RAM_MIB
defaults() {
    HOST_CPUS="$1" HOST_RAM_MIB="$2"
    default_sizes
    [ "$DEFAULT_CPUS" = "$3" ] || bad "$1 CPUs: default $DEFAULT_CPUS, wanted $3"
    [ "$DEFAULT_RAM_MIB" = "$4" ] || bad "$2 MiB: default $DEFAULT_RAM_MIB, wanted $4"
}
defaults 32 61686 24 30720
defaults 8 16384 6 8192
defaults 4 8192 3 4096
defaults 3 8000 2 3072
defaults 1 4096 1 2048

# They're in one place: neither backend sets them
for name in DEFAULT_CPUS DEFAULT_RAM_MIB DEFAULT_DISK_GIB RAM_RESERVE_MIB DISK_RESERVE_GIB ISO_ROOM_GIB; do
    if grep -rnE "^[[:space:]]*$name=" "$REPO_DIR/host/linux" "$REPO_DIR/host/mac" "$REPO_DIR/host/linux.sh" "$REPO_DIR/host/mac.sh"; then
        bad "a backend sets $name"
    fi
done
[ "${DEFAULT_DISK_GIB:-}" = 80 ] || bad "the default disk isn't 80 GiB"
[ "${RAM_RESERVE_MIB:-}" = 4096 ] || bad "the memory reserve isn't 4 GiB"
[ "${DISK_RESERVE_GIB:-}" = 10 ] || bad "the disk reserve isn't 10 GiB"
[ "${ISO_ROOM_GIB:-}" = 5 ] || bad "the room for the ISO isn't 5 GiB"

[ "$FAILED" -eq 0 ] && echo "sizes: ok"
exit "$FAILED"
