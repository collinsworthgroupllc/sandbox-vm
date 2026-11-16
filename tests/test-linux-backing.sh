#!/bin/bash
# --remove keeps a file another VM uses, and a disk another VM's disk is a qcow2 overlay on (a
# linked clone) counts. linux_scan_domain_files (host/linux/domains.sh) lists each VM's backing
# files, from its live XML and from the storage pools, a few levels down, and linux_rm_add
# (host/linux/remove.sh) keeps a file on that list, however it's named. This runs it with libvirt
# replaced by shell functions that give made-up XML: nothing on this host is read or changed.

# The copied-out functions, which ShellCheck doesn't follow, call these and set LINUX_DOM_FILES
# shellcheck disable=SC2034,SC2153,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# As setup.sh runs it: a command in the scan that fails would end it early
set -eo pipefail

eval "$(sed -n "/^LINUX_PY_XML='$/,/^'$/p;/^LINUX_PY_[A-Z_]*=\"\$LINUX_PY_XML\"'$/,/^'$/p" "$REPO_DIR/host/linux/domains.sh")"
for name in linux_backing_files linux_volume_disks linux_scan_domain_files; do
    eval "$(sed -n "/^$name() {\$/,/^}\$/p" "$REPO_DIR/host/linux/domains.sh")"
done
eval "$(sed -n '/^linux_rm_others_resolved() {$/,/^}$/p;/^linux_rm_add() {$/,/^}$/p' "$REPO_DIR/host/linux/remove.sh")"
command -v linux_scan_domain_files >/dev/null || { bad "host/linux/domains.sh has no linux_scan_domain_files"; exit 1; }
LINUX_TAB=$'\t'
# virsh_answers gives libvirt's answers. Each VM's config is the same live and as it starts next
# (--inactive), unless SAVED answers for that.
linux_virsh_ro() {
    local args=() a
    for a in "$@"; do [ "$a" = --inactive ] || args+=("$a"); done
    if [ "${#args[@]}" -ne "$#" ] && declare -F saved_answers >/dev/null && saved_answers "${args[@]}"; then return 0; fi
    virsh_answers "${args[@]}"
}

# Two VMs: "base" with its own disk, and "clone", whose disk is an overlay on base's disk, which is
# itself an overlay on a golden image. The clone is off, so its XML shows no backing store, and
# only the pool knows the chain.
linux_domains() { printf '%s\n' "u-base base" "u-clone clone"; }
virsh_answers() {
    case "$*" in
      "domblklist u-base --details") printf 'Type Device Target Source\n---\nfile disk vda /vms/base/disk.qcow2\nfile cdrom sda /vms/base/seed.iso\n' ;;
      "domblklist u-clone --details") printf 'Type Device Target Source\n---\nfile disk vda /vms/clone/disk.qcow2\n' ;;
      "dumpxml u-base") echo "<domain><devices><disk><source file='/vms/base/disk.qcow2'/><backingStore/></disk></devices></domain>" ;;
      "dumpxml u-clone") echo "<domain><devices><disk><source file='/vms/clone/disk.qcow2'/></disk></devices></domain>" ;;
      "vol-dumpxml /vms/clone/disk.qcow2") echo "<volume><target><path>/vms/clone/disk.qcow2</path></target><backingStore><path>/vms/base/disk.qcow2</path></backingStore></volume>" ;;
      "vol-dumpxml /vms/base/disk.qcow2") echo "<volume><target><path>/vms/base/disk.qcow2</path></target><backingStore><path>/vms/golden.qcow2</path></backingStore></volume>" ;;
      "vol-dumpxml /vms/golden.qcow2") echo "<volume><target><path>/vms/golden.qcow2</path></target></volume>" ;;
      *) return 1 ;;
    esac
}

linux_scan_domain_files
[ "$LINUX_DOM_SCAN" = ok ] || bad "the scan failed"
list="$(printf '%s\n' "${LINUX_DOM_FILES[@]}")"
for want in "u-clone${LINUX_TAB}clone${LINUX_TAB}backing$LINUX_TAB-$LINUX_TAB/vms/base/disk.qcow2" \
            "u-clone${LINUX_TAB}clone${LINUX_TAB}backing$LINUX_TAB-$LINUX_TAB/vms/golden.qcow2" \
            "u-base${LINUX_TAB}base${LINUX_TAB}backing$LINUX_TAB-$LINUX_TAB/vms/golden.qcow2" \
            "u-base${LINUX_TAB}base${LINUX_TAB}cdrom${LINUX_TAB}sda$LINUX_TAB/vms/base/seed.iso"; do
    grep -qxF -- "$want" <<<"$list" || bad "the scan doesn't list: ${want//$LINUX_TAB/ | }"
done
[ "$(grep -c "${LINUX_TAB}backing$LINUX_TAB" <<<"$list")" -eq 3 ] || bad "the scan lists other backing files: $list"

# A VM's live XML lists the chain too, nested
virsh_answers() {
    case "$*" in
      "domblklist u-base --details") printf 'Type Device Target Source\n---\nfile disk vda /vms/base/disk.qcow2\n' ;;
      "dumpxml u-base") echo "<domain><devices><disk><source file='/vms/base/disk.qcow2'/><backingStore type='file'><source file='/vms/mid.qcow2'/><backingStore type='file'><source file='/vms/root.qcow2'/><backingStore/></backingStore></backingStore></disk></devices></domain>" ;;
      *) return 1 ;;
    esac
}
linux_domains() { echo "u-base base"; }
linux_scan_domain_files
list="$(printf '%s\n' "${LINUX_DOM_FILES[@]}")"
for want in /vms/mid.qcow2 /vms/root.qcow2; do
    grep -qxF -- "u-base${LINUX_TAB}base${LINUX_TAB}backing$LINUX_TAB-$LINUX_TAB$want" <<<"$list" ||
        bad "the scan doesn't list $want from the live XML: $list"
done

# A disk in the config the VM starts with next only (attach-disk --config), and a disk that is a
# storage pool's volume, by its path: from vol-path, or for a pool that isn't running, its folder
virsh_answers() {
    case "$*" in
      "domblklist u-base --details") printf 'Type Device Target Source\n---\nfile disk vda /vms/base/disk.qcow2\nvolume cdrom sdb x.iso\nvolume disk vdc data.qcow2\n' ;;
      "dumpxml u-base") echo "<domain><devices><disk type='volume' device='cdrom'><source pool='isos' volume='x.iso'/><target dev='sdb'/></disk><disk type='volume' device='disk'><source pool='off' volume='data.qcow2'/><target dev='vdc'/></disk></devices></domain>" ;;
      "vol-path --pool isos x.iso") echo /pools/isos/x.iso ;;
      "pool-dumpxml off") echo "<pool type='dir'><name>off</name><target><path>/pools/off</path></target></pool>" ;;
      *) return 1 ;;
    esac
}
saved_answers() {
    case "$*" in
      "domblklist u-base --details") printf 'Type Device Target Source\n---\nfile disk vda /vms/base/disk.qcow2\nfile disk vdb /vms/base/added.qcow2\n' ;;
      *) return 1 ;;
    esac
}
linux_scan_domain_files
[ "$LINUX_DOM_SCAN" = ok ] || bad "the scan with a saved disk and pool volumes failed"
list="$(printf '%s\n' "${LINUX_DOM_FILES[@]}")"
for want in "disk${LINUX_TAB}vdb$LINUX_TAB/vms/base/added.qcow2" "cdrom${LINUX_TAB}sdb$LINUX_TAB/pools/isos/x.iso" \
            "disk${LINUX_TAB}vdc$LINUX_TAB/pools/off/data.qcow2"; do
    grep -qxF -- "u-base${LINUX_TAB}base$LINUX_TAB$want" <<<"$list" || bad "the scan doesn't list: ${want//$LINUX_TAB/ | }"
done
[ "$(grep -c "${LINUX_TAB}vda$LINUX_TAB" <<<"$list")" -eq 1 ] || bad "the scan lists a disk twice: $list"
grep -q "${LINUX_TAB}x.iso\$" <<<"$list" && bad "the scan lists a volume by its name: $list"
# A VM whose disks libvirt doesn't list: the scan failed, as it can't say what that VM uses
virsh_answers() { case "$*" in "domblklist u-clone --details") return 1 ;; *) printf 'Type Device Target Source\n---\n' ;; esac; }
unset -f saved_answers
linux_domains() { printf '%s\n' "u-base base" "u-clone clone"; }
linux_scan_domain_files
[ "$LINUX_DOM_SCAN" = failed ] || bad "the scan was ok though one VM's disks weren't listed"
linux_domains() { echo "u-base base"; }
# Creating a VM stops then too: its folder checks would pass on an empty list. Without libvirt, the
# preconditions say so instead.
eval "$(sed -n '/^linux_check_storage_dir() {$/,/^}$/p' "$REPO_DIR/host/linux/storage.sh")"
eval "$(grep -E '^(DIGIT|ALNUM)=' "$REPO_DIR/host/names.sh")"
linux_shared_folder() { return 1; }
linux_unmounted_fstab_dir() { return 1; }
linux_fact_problem() { echo "problem: $1"; }
python3() { :; }
LINUX_STORAGE_DIR=/srv/vms/new LINUX_DIR="$REPO_DIR/host/linux"
out="$(LINUX_LIBVIRT_OK=true linux_check_storage_dir)"
[[ "$out" == *"didn't list its VMs and their disks"* ]] || bad "creating a VM went on after a failed scan: $out"
out="$(LINUX_LIBVIRT_OK=false linux_check_storage_dir)"
[[ "$out" != *"didn't list its VMs"* ]] || bad "without libvirt, the folder check blamed the scan: $out"
unset -f python3

# --remove keeps a file another VM uses, also when that VM names it another way: here a backing
# file named relative to its overlay's folder
mkdir -p "$T/vms/base" "$T/vms/clone"
: >"$T/vms/base/disk.qcow2"; : >"$T/vms/base/serial.log"
LINUX_RM_OTHERS="$T/vms/clone/../base/disk.qcow2${LINUX_TAB}clone"$'\n'
LINUX_RM_FILES=(); LINUX_RM_KEPT=()
linux_rm_others_resolved
linux_rm_add "$T/vms/base/disk.qcow2"
linux_rm_add "$T/vms/base/serial.log"
[ "${LINUX_RM_FILES[*]}" = "$T/vms/base/serial.log" ] || bad "--remove would delete: ${LINUX_RM_FILES[*]}"
[ "${LINUX_RM_KEPT[*]}" = "$T/vms/base/disk.qcow2: the VM 'clone' uses it too" ] ||
    bad "--remove didn't keep the disk the clone is built on: ${LINUX_RM_KEPT[*]}"

# A backslash in a path is kept as it is (awk -v would read it as an escape)
mkdir -p "$T/vms/a\\tb"
: >"$T/vms/a\\tb/disk.qcow2"
LINUX_RM_OTHERS="$T/vms/a\\tb/disk.qcow2${LINUX_TAB}other"$'\n'
LINUX_RM_FILES=(); LINUX_RM_KEPT=()
linux_rm_others_resolved
linux_rm_add "$T/vms/a\\tb/disk.qcow2"
[ "${#LINUX_RM_FILES[@]}" -eq 0 ] || bad "--remove would delete a shared disk with a backslash in its path"

# A file name that isn't UTF-8 doesn't drop the other backing files
virsh_answers() {
    case "$*" in
      "dumpxml u-odd") printf "<domain><devices><disk><backingStore><source file='/vms/caf\351.qcow2'/><backingStore><source file='/vms/good.qcow2'/></backingStore></backingStore></disk></devices></domain>" ;;
      *) return 1 ;;
    esac
}
got="$(linux_backing_files u-odd /vms/odd/disk.qcow2)"
grep -qxF /vms/good.qcow2 <<<"$got" || bad "a name that isn't UTF-8 dropped the other backing files: $got"
[ "$(grep -c . <<<"$got")" -eq 2 ] || bad "the backing files with a name that isn't UTF-8: $got"

# After the install, the seed disc is ejected; when libvirt doesn't list it, setup.sh says so rather
# than leave it attached without a word (host/linux/create.sh)
eject="$(sed -n '/# The seed disc is only needed during the install/,/^    fi$/p' "$REPO_DIR/host/linux/create.sh")"
[ -n "$eject" ] || bad "host/linux/create.sh has no seed disc eject"
warn() { echo "WARN: $*"; }
linux_virsh() { echo "virsh $*" >>"$T/virsh"; }
dir=/vms/new uuid=u-new
linux_virsh_ro() { printf 'Type Device Target Source\n---\nfile cdrom sda /vms/new/seed.iso\n'; }
: >"$T/virsh"
out="$(eval "$eject")"
[ -z "$out" ] && [ "$(cat "$T/virsh")" = "virsh change-media u-new sda --eject --config" ] || bad "the seed disc wasn't ejected: $out $(cat "$T/virsh")"
linux_virsh_ro() { return 1; }
out="$(eval "$eject")"
case "$out" in "WARN: Couldn't find the seed disc"*) ;; *) bad "a seed disc libvirt didn't list was left without a word: $out" ;; esac

[ "$FAILED" -ne 0 ] || echo "--remove and backing files: ok"
exit "$FAILED"
