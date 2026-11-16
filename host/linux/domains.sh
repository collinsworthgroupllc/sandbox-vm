# shellcheck shell=bash
# libvirt's VMs (domains): listing them by UUID, and the folders each one's files are in.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# "UUID NAME" for each libvirt VM: the running ones, or all with --all. Everything after a lookup
# uses the UUID, because virsh reads a bare number as a running VM's Id and a UUID-shaped string as
# a UUID before it tries names: given a VM named "33", virsh would act on the VM with Id 33.
linux_domains() {
    local out="" line uuid name
    # Older virsh can't print UUIDs and names together; then look each name up by its UUID.
    if ! out="$(linux_virsh_ro list "$@" --uuid --name 2>/dev/null)"; then
        out="$(linux_virsh_ro list "$@" --uuid 2>/dev/null)" || return 1
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        uuid="${line%% *}"
        if [ "$uuid" = "$line" ]; then
            name="$(linux_virsh_ro domname "$uuid" 2>/dev/null)" || continue
        else
            name="${line#* }"
        fi
        printf '%s %s\n' "$uuid" "$name"
    done <<<"$out"
}

# linux_list_domains [--all]: as linux_domains, but stops if libvirt doesn't answer: "no VMs" would
# make a taken name look free. Callers take this into a variable first, with || exit 1, and loop over
# that: a loop reading from < <(...) would carry on with no VMs, because a stop in there ends only
# that subshell.
linux_list_domains() {
    linux_domains "$@" || die "libvirt didn't answer ($LINUX_URI), so setup.sh can't tell which VMs exist. Start it with: $LINUX_START_LIBVIRT"
}

# The UUID of the VM named exactly $1; fails if there's none.
linux_domain_uuid() {
    local uuid name domains
    domains="$(linux_list_domains --all)" || exit 1
    while read -r uuid name; do
        if [ -n "$uuid" ] && [ "$name" = "$1" ]; then
            echo "$uuid"
            return 0
        fi
    done <<<"$domains"
    return 1
}

# Every libvirt VM's name, one per line (common.sh's check for two VMs with the same hostname).
backend_vm_names() {
    local uuid name domains
    domains="$(linux_list_domains --all)" || exit 1
    while read -r uuid name; do
        if [ -n "$uuid" ]; then printf '%s\n' "$name"; fi
    done <<<"$domains"
}

# The start of LINUX_PY_BACKING and LINUX_PY_VOLUMES: DOCS, the XML documents on stdin, which are
# separated by NUL bytes, and out, which prints its fields with a tab between them
LINUX_PY_XML='
import sys, xml.etree.ElementTree as ET
# A byte that is not UTF-8 (in a file name) goes through the parser as a private-use character and
# comes back as the byte, so the names come out as they are and the others are not dropped
def hide(s):
    return "".join(chr(0xF0000 + ord(c) - 0xDC00) if 0xDC80 <= ord(c) <= 0xDCFF else c for c in s)
def show(s):
    return "".join(chr(0xDC00 + ord(c) - 0xF0000) if 0xF0080 <= ord(c) <= 0xF00FF else c for c in s)
def out(*fields):
    sys.stdout.buffer.write((show("\t".join(fields)) + "\n").encode("utf-8", "surrogateescape"))
DOCS = []
for text in hide(sys.stdin.buffer.read().decode("utf-8", "surrogateescape")).split("\0"):
    try:
        DOCS.append(ET.fromstring(text))
    except ET.ParseError:
        pass
'

# The backing files in libvirt XML on stdin (a VM's, or its disks' storage volumes'), one per line:
# what a qcow2 overlay (a linked clone) reads from, and what that reads from, and so on
LINUX_PY_BACKING="$LINUX_PY_XML"'
for root in DOCS:
    for store in root.iter("backingStore"):
        for e in store.findall("source"):
            if e.get("file"):
                out(e.get("file"))
        for e in store.findall("path"):
            if e.text and e.text.strip():
                out(e.text.strip())
'

# The disks in a VM's XML on stdin that are a storage pool's volume (<disk type="volume">), one
# "DEVICE<TAB>TARGET<TAB>POOL<TAB>VOLUME" line each
LINUX_PY_VOLUMES="$LINUX_PY_XML"'
for root in DOCS:
    for disk in root.iter("disk"):
        source, target = disk.find("source"), disk.find("target")
        if disk.get("type") != "volume" or source is None or not source.get("pool") or not source.get("volume"):
            continue
        dev = target.get("dev") if target is not None and target.get("dev") else "-"
        out(disk.get("device") or "disk", dev, source.get("pool"), source.get("volume"))
'

# The folder of the storage pool in the XML on stdin (pool-dumpxml)
LINUX_PY_POOL_PATH="$LINUX_PY_XML"'
for root in DOCS:
    e = root.find("target/path")
    if e is not None and e.text and e.text.strip():
        out(e.text.strip())
'

# linux_backing_files UUID FILE...: the backing files under the VM's disk FILEs, one per line, from
# its live XML, the XML it starts with next, and the storage pools, which libvirt reads as root, so a
# VM that's off counts too
linux_backing_files() {
    local uuid="$1" file found="" next depth=0
    shift
    found="$({ linux_virsh_ro dumpxml "$uuid" 2>/dev/null; printf '\0'
        linux_virsh_ro dumpxml --inactive "$uuid" 2>/dev/null; printf '\0'
        for file in "$@"; do linux_virsh_ro vol-dumpxml "$file" 2>/dev/null; printf '\0'; done
    } | python3 -I -c "$LINUX_PY_BACKING" | sort -u)"
    next="$found"
    # Each base image's own base, a few levels down
    while [ -n "$next" ] && [ "$depth" -lt 8 ]; do
        next="$(while IFS= read -r file; do linux_virsh_ro vol-dumpxml "$file" 2>/dev/null; printf '\0'; done <<<"$next" |
            python3 -I -c "$LINUX_PY_BACKING" | sort -u | { grep -vxF -f <(printf '%s\n' "$found") || true; })"
        [ -z "$next" ] || found="$(printf '%s\n%s\n' "$found" "$next" | sort -u)"
        depth=$((depth + 1))
    done
    [ -z "$found" ] || printf '%s\n' "$found"
}

# linux_volume_disks UUID: the VM's disks that are a storage pool's volume, live and in the XML it
# starts with next, as domblklist --details lines "file DEVICE TARGET PATH", with the volume's path
# from its pool. Fails if the VM's XML can't be read.
linux_volume_disks() {
    local list device target pool volume path
    list="$({ linux_virsh_ro dumpxml "$1" && printf '\0' && linux_virsh_ro dumpxml --inactive "$1"; } 2>/dev/null |
        python3 -I -c "$LINUX_PY_VOLUMES" | sort -u)" || return 1
    while IFS=$'\t' read -r device target pool volume; do
        [ -n "$volume" ] || continue
        # vol-path needs the pool running; for one that isn't, its folder and the volume's name
        if ! path="$(linux_virsh_ro vol-path --pool "$pool" "$volume" 2>/dev/null)" || [ -z "$path" ]; then
            path="$(linux_virsh_ro pool-dumpxml "$pool" 2>/dev/null | python3 -I -c "$LINUX_PY_POOL_PATH")" || path=""
            [ -z "$path" ] || path="$path/$volume"
        fi
        # A pool libvirt doesn't have: no path is known, and the VM can't start with that disk
        [ -n "$path" ] || continue
        printf 'file %s %s %s\n' "$device" "$target" "$path"
    done <<<"$list"
}

# Every defined VM's file-backed disks and CD images, as LINUX_DOM_FILES entries
# "UUID<TAB>NAME<TAB>DEVICE<TAB>TARGET<TAB>PATH" (DEVICE is disk, cdrom, or backing for a disk's
# backing file, whose TARGET is -): in its live config, the one it starts with next (a disk added
# with attach-disk --config, say), and a storage pool's volumes by their path. LINUX_DOM_SCAN says
# whether every VM's disks could be listed: ok, or failed (then the list is empty but proves nothing).
linux_scan_domain_files() {
    local uuid name dtype device target src domains="" disks live saved volumes entry seen
    LINUX_DOM_FILES=()
    LINUX_DOM_SCAN=failed
    domains="$(linux_domains --all)" || return 0
    while read -r uuid name; do
        [ -n "$uuid" ] || continue
        # The entries so far, one per line (no associative arrays: bash 3.2, as host/linux.sh says)
        disks=(); seen=$'\n'
        if ! live="$(linux_virsh_ro domblklist "$uuid" --details 2>/dev/null)" ||
                ! saved="$(linux_virsh_ro domblklist "$uuid" --inactive --details 2>/dev/null)" ||
                ! volumes="$(linux_volume_disks "$uuid")"; then
            LINUX_DOM_FILES=()
            return 0
        fi
        while read -r dtype device target src; do
            if [ "$dtype" != file ] || [ -z "$src" ] || [ "$src" = - ]; then continue; fi
            entry="$uuid$LINUX_TAB$name$LINUX_TAB$device$LINUX_TAB$target$LINUX_TAB$src"
            case "$seen" in *$'\n'"$entry"$'\n'*) continue ;; esac
            seen="$seen$entry"$'\n'
            LINUX_DOM_FILES+=("$entry")
            [ "$device" != disk ] || disks+=("$src")
        done < <(printf '%s\n' "$live" | tail -n +3; printf '%s\n' "$saved" | tail -n +3
                 [ -z "$volumes" ] || printf '%s\n' "$volumes")
        [ "${#disks[@]}" -gt 0 ] || continue
        while IFS= read -r src; do
            [ -z "$src" ] || LINUX_DOM_FILES+=("$uuid$LINUX_TAB$name${LINUX_TAB}backing$LINUX_TAB-$LINUX_TAB$src")
        done < <(linux_backing_files "$uuid" "${disks[@]}")
    done <<<"$domains"
    LINUX_DOM_SCAN=ok
}

# Which of the paths after the folder $1 are inside it, by their index (from 0), one per line: by
# the path as given, or with symlinks resolved on both sides (a link to the folder, or from it).
LINUX_PY_INSIDE='
import os, sys
def inside(path, top):
    return path.startswith(top.rstrip("/") + "/")
top = sys.argv[1]
real_top = os.path.realpath(top)
for i, path in enumerate(sys.argv[2:]):
    if inside(path, top) or inside(os.path.realpath(path), real_top):
        print(i)
'

# The VMs libvirt knows that keep files (disks or CD images) in the folder $1, one line
# "NAME<TAB>FILE, FILE" each; nothing if none does. Fails if libvirt's VMs couldn't be listed (or
# the paths compared), so whether one uses the folder isn't known. It uses the scan made already
# (backend_name_taken makes one before backend_host_facts does) and scans only if there's none.
linux_folder_users() {
    local entry owner path inside="" i k found file names=() paths=() owners=() files=()
    [ -n "${LINUX_DOM_SCAN:-}" ] || linux_scan_domain_files
    [ "$LINUX_DOM_SCAN" = ok ] || return 1
    for entry in ${LINUX_DOM_FILES[@]+"${LINUX_DOM_FILES[@]}"}; do
        IFS=$'\t' read -r _ owner _ _ path <<<"$entry"
        names+=("$owner")
        paths+=("$path")
    done
    (( ${#paths[@]} > 0 )) || return 0
    inside="$(python3 -I -c "$LINUX_PY_INSIDE" "$1" "${paths[@]}")" || return 1
    while IFS= read -r i; do
        [[ "$i" =~ ^[0-9]+$ ]] || continue
        found=""
        for (( k = 0; k < ${#owners[@]}; k++ )); do
            [ "${owners[k]}" != "${names[i]}" ] || found=$k
        done
        if [ -z "$found" ]; then
            owners+=("${names[i]}")
            files+=("")
            found=$(( ${#owners[@]} - 1 ))
        fi
        file="$(basename "${paths[i]}")"
        case ", ${files[found]}, " in
          *", $file, "*) ;;
          *) files[found]="${files[found]:+${files[found]}, }$file" ;;
        esac
    done <<<"$inside"
    for (( k = 0; k < ${#owners[@]}; k++ )); do
        printf '%s\t%s\n' "${owners[k]}" "${files[k]}"
    done
}
