#!/bin/bash
# Tests setup.sh's check of Ubuntu's signature on a release's SHA256SUMS (verify_release_sums and
# check_signature_tool in host/common/ubuntu-iso.sh), offline. tests/fixtures has SHA256SUMS and
# SHA256SUMS.gpg as Ubuntu published them for Xubuntu 26.04.1; downloads are stubbed.

# ubuntu-iso.sh, which ShellCheck doesn't follow here, reads these variables and calls these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
FIXTURES="$REPO_DIR/tests/fixtures"

if ! command -v gpgv >/dev/null 2>&1; then
    echo "skipped: gpgv isn't installed (macOS: brew install gnupg)"
    exit 77
fi

# What setup.sh would have set. The fingerprint and key are the real ones: a change to either that
# no longer matches Ubuntu's signature fails here.
CDIMAGE_SIGNER_FPR="$(sed -n 's/^CDIMAGE_SIGNER_FPR="\(.*\)"$/\1/p' "$REPO_DIR/host/common.sh")"
CDIMAGE_KEY_FILE="$REPO_DIR/host/common/ubuntu-cdimage-key.gpg"
ISO_FILENAME=xubuntu-26.04.1-desktop-amd64.iso
ISO_URL_BASE=https://example.invalid/release
SIGNATURE_CHECK=true
PROBLEMS=()
GOOD_SHA256="$(awk -v f="*$ISO_FILENAME" '$2 == f {print $1}' "$FIXTURES/SHA256SUMS")"
ISO_SHA256="$GOOD_SHA256"
# The ISO code keeps its downloads here, which make_temp_dir (host/common/helpers.sh) makes in setup.sh
TEMP_DIR="$T"

# The stubs. curl is called as: curl -fsSL --max-time 30 -o FILE URL
SUMS_DIR="$FIXTURES"
make_temp_dir() { :; }
die() { echo "die: $*"; exit 1; }
warn() { echo "warn: $*"; }
ok() { echo "ok: $*"; }
curl() {
    [ -n "$SUMS_DIR" ] || return 22
    cp "$SUMS_DIR/${6##*/}" "$5"
}

# shellcheck source=/dev/null
. "$REPO_DIR/host/common/ubuntu-iso.sh"

# verifies NAME STATUS TEXT: verify_release_sums must exit with STATUS and print TEXT. A command it
# calls that no stub stands in for fails the case.
verifies() {
    local out rc=0
    out="$(verify_release_sums 2>&1)" || rc=$?
    case "$rc:$out" in
      *"command not found"*) bad "$1: a command is missing: $out" ;;
      "$2":*"$3"*) echo "pass: $1" ;;
      *) bad "$1 (exit status $rc): $out" ;;
    esac
}
# problems NAME COUNT: check_signature_tool must leave COUNT problems
problems() {
    PROBLEMS=()
    check_signature_tool
    if [ "${#PROBLEMS[@]}" -eq "$2" ]; then
        echo "pass: $1"
    else
        bad "$1 (${#PROBLEMS[@]} problems)"
    fi
}

verifies "Ubuntu's signature with the shipped key" 0 "signed by Ubuntu's CD image key"
problems "gpgv installed: no problem" 0

mkdir "$TEMP_DIR/changed"
cp "$FIXTURES/SHA256SUMS" "$FIXTURES/SHA256SUMS.gpg" "$TEMP_DIR/changed/"
echo "0000 *another.iso" >>"$TEMP_DIR/changed/SHA256SUMS"
SUMS_DIR="$TEMP_DIR/changed"
verifies "a changed SHA256SUMS stops" 1 "isn't signed by"
SUMS_DIR=""
verifies "a failed download stops" 1 "Couldn't download"
SUMS_DIR="$FIXTURES"

ISO_SHA256=0000
verifies "a checksum the signed file doesn't list stops" 1 "different checksum"
ISO_SHA256="$GOOD_SHA256"

key="$CDIMAGE_KEY_FILE"
CDIMAGE_KEY_FILE="$TEMP_DIR/no-key.gpg"
: >"$CDIMAGE_KEY_FILE"
verifies "a key file without the key stops" 1 "isn't signed by"
CDIMAGE_KEY_FILE="$key"

fpr="$CDIMAGE_SIGNER_FPR"
CDIMAGE_SIGNER_FPR=0000000000000000000000000000000000000000
verifies "a good signature by any other key stops" 1 "isn't signed by"
CDIMAGE_SIGNER_FPR="$fpr"

# Without gpgv: the tools verify_release_sums needs, and no others
mkdir "$TEMP_DIR/bin"
for tool in awk chmod cp mkdir; do
    ln -s "$(command -v "$tool")" "$TEMP_DIR/bin/$tool"
done
path="$PATH"
PATH="$TEMP_DIR/bin"
problems "no gpgv: a problem before anything changes" 1
verifies "no gpgv at the check itself: it stops" 1 "isn't signed by"
SIGNATURE_CHECK=false
problems "no gpgv with --no-signature-check: no problem" 0
SUMS_DIR=""
verifies "--no-signature-check warns and downloads nothing" 0 "rests on HTTPS alone"
PATH="$path"

exit "$FAILED"
