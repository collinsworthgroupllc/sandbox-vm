#!/bin/bash
# fetch_iso (host/common/ubuntu-iso.sh) must download the installer ISO as you, so curl keeps your
# proxy settings, which sudo drops. On Linux the cache is root's: curl writes into a folder of yours
# in the cache, and sudo moves the checked ISO into place as root's. On a Mac the cache is yours.
#
# Nothing here downloads anything or uses sudo. curl and sudo are stand-ins, and the cache is a temp
# folder. Like sudo's env_reset, the stand-in sudo runs its command with an empty environment.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
set +e
die() { echo "die: $*"; exit 1; }
info() { :; }
ok() { :; }
warn() { :; }

# curl -fL --progress-bar -o FILE URL: writes a small stand-in ISO to FILE, and notes the proxy it
# had and the mode of FILE's folder
mkdir "$T/bin"
cat >"$T/bin/curl" <<'EOF_CURL'
#!/bin/sh
here="$(dirname "$0")/.."
out=""
while [ $# -gt 0 ]; do
    [ "$1" != -o ] || out="$2"
    shift
done
if [ -n "$(find "$(dirname "$out")" -prune -perm 0700)" ]; then mode=700; else mode=other; fi
echo "proxy=${https_proxy:-none} out=$out folder=$mode" >>"$here/curl.log"
[ ! -e "$here/curl-fails" ] || exit 22
echo 'a stand-in ISO' >"$out"
EOF_CURL
chmod +x "$T/bin/curl"
PATH="$T/bin:$PATH"
sudo() {
    echo "sudo $*" >>"$T/sudo.log"
    # Only root can give a file to root; the log shows it was asked
    [ "$1" != chown ] || return 0
    env -i PATH="$PATH" "$@"
}

echo 'a stand-in ISO' >"$T/want"
GOOD_SHA256="$(sha256_file "$T/want")"
ISO_FILENAME=x.iso ISO_URL=https://example.invalid/x.iso ISO_URL_BASE=https://example.invalid
DRY_RUN=false
export https_proxy=http://proxy.invalid:3128
ME="$(id -un)"

# fetches NAME SUDO SHA256 [FAILS]: runs fetch_iso on the cache $T/NAME, with ISO_SUDO=SUDO and a
# umask of 077; it must fail when FAILS is given, and succeed otherwise. The cache is mode 755 when
# made here, whatever your umask, so the Mac case can tell it from a folder of mode 700.
fetches() {
    local rc=0
    : >"$T/curl.log"
    : >"$T/sudo.log"
    [ -d "$T/$1" ] || mkdir -m 755 "$T/$1"
    ISO_SUDO="$2" ISO_SHA256="$3"
    (umask 077; fetch_iso "$T/$1") >"$T/out" 2>&1 || rc=$?
    if [ -n "${4:-}" ] && [ "$rc" -eq 0 ]; then
        bad "$1: fetch_iso didn't fail"
    elif [ -z "${4:-}" ] && [ "$rc" -ne 0 ]; then
        bad "$1: fetch_iso failed: $(cat "$T/out")"
    fi
}

# --- Linux: the cache is root's ---
cache="$T/linux" stage="$T/linux/.download-$ME"
fetches linux sudo "$GOOD_SHA256"
case "$(cat "$T/curl.log")" in
  "proxy=$https_proxy out=$stage/x.iso.part."??????" folder=700") ;;
  *) bad "linux: curl didn't run as you, in a file of its own in your folder: $(cat "$T/curl.log")" ;;
esac
part="$(sed -n 's/.* out=\([^ ]*\) .*/\1/p' "$T/curl.log")"
grep -qx "sudo install -d -m 700 -o $ME $stage" "$T/sudo.log" || bad "linux: the folder isn't made yours, mode 700"
grep -qx "sudo chown root:root $part" "$T/sudo.log" || bad "linux: the ISO isn't made root's"
grep -qx "sudo mv $part $cache/x.iso" "$T/sudo.log" || bad "linux: the ISO isn't moved into the cache"
cmp -s "$cache/x.iso" "$T/want" || bad "linux: the cache has no ISO, or the wrong one"
[ -n "$(find "$cache/x.iso" -perm 0644)" ] || bad "linux: the ISO isn't mode 644"
[ -z "$(ls -A "$stage")" ] || bad "linux: the download folder isn't empty: $(ls -A "$stage")"

# Another run's download, going now, is left alone; one a killed run left an hour ago is removed
rm "$cache/x.iso"
echo going >"$stage/x.iso.part.other1"
echo left >"$stage/x.iso.part.killed"
echo left >"$stage/x.iso.part"
touch -t 202001010000 "$stage/x.iso.part.killed" "$stage/x.iso.part"
fetches linux sudo "$GOOD_SHA256"
[ "$(cat "$stage/x.iso.part.other1" 2>/dev/null)" = going ] || bad "linux: another run's download was touched"
[ "$(ls -A "$stage")" = x.iso.part.other1 ] || bad "linux: a killed run's download wasn't removed: $(ls -A "$stage")"
grep -q "install" "$T/sudo.log" && bad "linux: the folder was made again"
cmp -s "$cache/x.iso" "$T/want" || bad "linux: the second run has no ISO, or the wrong one"

# A download that fails, or doesn't match, leaves nothing behind
fetches bad-sum sudo 0000000000000000000000000000000000000000000000000000000000000000 fails
[ "$(ls -A "$T/bad-sum")" = ".download-$ME" ] && [ -z "$(ls -A "$T/bad-sum/.download-$ME")" ] ||
    bad "bad-sum: left $(ls -A "$T/bad-sum" "$T/bad-sum/.download-$ME")"
touch "$T/curl-fails"
fetches no-download sudo "$GOOD_SHA256" fails
[ "$(ls -A "$T/no-download")" = ".download-$ME" ] && [ -z "$(ls -A "$T/no-download/.download-$ME")" ] ||
    bad "no-download: left $(ls -A "$T/no-download" "$T/no-download/.download-$ME")"
rm "$T/curl-fails"

# --- A Mac: the cache is yours, and sudo isn't used ---
fetches mac "" "$GOOD_SHA256"
case "$(cat "$T/curl.log")" in
  "proxy=$https_proxy out=$T/mac/x.iso.part."??????" folder=other") ;;
  *) bad "mac: curl didn't download into a file of its own in the cache: $(cat "$T/curl.log")" ;;
esac
[ ! -s "$T/sudo.log" ] || bad "mac: sudo was used: $(cat "$T/sudo.log")"
cmp -s "$T/mac/x.iso" "$T/want" || bad "mac: the cache has no ISO, or the wrong one"
[ -n "$(find "$T/mac/x.iso" -perm 0644)" ] || bad "mac: the ISO isn't mode 644"
[ "$(ls -A "$T/mac")" = x.iso ] || bad "mac: left $(ls -A "$T/mac")"

[ "$FAILED" -eq 0 ] && echo "ISO download: ok"
exit "$FAILED"
