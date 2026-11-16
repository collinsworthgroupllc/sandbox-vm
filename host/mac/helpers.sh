# shellcheck shell=bash
# Small helpers: sizes, UUIDs, reading plists, disk usage.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.


# A fresh uppercase UUID (UTM's own format; utmctl matches UUIDs exactly).
mac_uuid() { uuidgen | tr '[:lower:]' '[:upper:]'; }

# One value from a plist: FILE KEY.PATH. plutil's "raw" output needs macOS 12,
# so fall back to python3's plistlib.
mac_plist_get() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null && return 0
    python3 -I - "$1" "$2" 2>/dev/null <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    value = plistlib.load(f)
for key in sys.argv[2].split("."):
    value = value[key]
print(value)
PY
}

# The space $1 takes on disk ("du -sk"), as "12.3 GiB", or "200 KiB" / "64 MiB" when small
# (a 200 KB seed ISO isn't "0.0 GiB").
mac_du() {
    local kib
    kib="$(du -sk "$1" 2>/dev/null | awk '{print $1}')"
    if ! [[ "$kib" =~ ^[0-9]+$ ]]; then
        printf 'unknown size'
    elif (( kib < 1024 )); then
        printf '%s KiB' "$kib"
    elif (( kib < 1048576 )); then
        printf '%s MiB' "$(( kib / 1024 ))"
    else
        fmt_gib "$(( kib / 1024 ))"
    fi
}
