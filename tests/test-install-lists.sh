#!/bin/bash
# verify-vm's lists of what the install put in place must match MANIFEST in install-into-target.sh:
# each file MANIFEST installs with mode 0755 in INSTALLED_PROGRAMS, each other one in
# INSTALLED_FILES. The lists may also hold the two files the install writes itself: the sshd drop-in
# (install-into-target.sh) and the bwrap profile (system-setup.sh). Nothing else.
#
# Nothing here runs a VM script. They're only read: the lists, and the variables they use, are
# copied out of verify-vm. So is check_install, which only looks at files, for its count: it runs on
# files in a temp folder.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"
INSTALL="$REPO_DIR/vm/install-into-target.sh"
SETUP="$REPO_DIR/vm/system-setup.sh"

for name in LIB_DIR VM_CONF TOOLS_CONF NET_CONF NET_DETECTED SSHD_DROP_IN BWRAP_PROFILE; do
    line="$(grep "^$name=\"[^\"\$]*\"\$" "$VERIFY")"
    if [ -z "$line" ]; then
        echo "FAILED: verify-vm has no $name"
        exit 1
    fi
    eval "$line"
done
for name in INSTALLED_PROGRAMS INSTALLED_FILES; do
    list="$(sed -n "/^$name=(\$/,/^)\$/p" "$VERIFY")"
    if [ -z "$list" ]; then
        echo "FAILED: verify-vm has no $name"
        exit 1
    fi
    eval "$list"
done
MANIFEST_LINES="$(sed -n "/^MANIFEST='\$/,/^'\$/p" "$INSTALL" | sed '1d;$d')"
if [ -z "$MANIFEST_LINES" ]; then
    echo "FAILED: couldn't read MANIFEST in install-into-target.sh"
    exit 1
fi

# The two files the install writes itself are where verify-vm looks
grep -qxF "SSHD_DROP_IN=\"$SSHD_DROP_IN\"" "$INSTALL" ||
    bad "verify-vm's SSHD_DROP_IN ($SSHD_DROP_IN) isn't the one install-into-target.sh writes"
grep -qxF "cat > $BWRAP_PROFILE <<'EOF'" "$SETUP" ||
    bad "verify-vm's BWRAP_PROFILE ($BWRAP_PROFILE) isn't the one system-setup.sh writes"

# in_words WORD LIST: whether WORD is one of LIST's space-separated words (no path has a space)
in_words() {
    case " $2 " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

# mismatches PROGRAMS FILES: prints each way the two lists (space-separated) differ from MANIFEST
mismatches() {
    local mode file dest path dests=""
    while read -r mode file dest; do
        [ -n "$mode" ] || continue
        dests="$dests $dest"
        if [ "$mode" = 0755 ]; then
            in_words "$dest" "$1" || echo "INSTALLED_PROGRAMS misses $dest (from $file, mode $mode)"
            ! in_words "$dest" "$2" || echo "INSTALLED_FILES has $dest, which is a program (mode $mode)"
        else
            in_words "$dest" "$2" || echo "INSTALLED_FILES misses $dest (from $file, mode $mode)"
            ! in_words "$dest" "$1" || echo "INSTALLED_PROGRAMS has $dest, which isn't a program (mode $mode)"
        fi
    done <<<"$MANIFEST_LINES"
    for path in $1 $2; do
        [ "$path" != "$SSHD_DROP_IN" ] && [ "$path" != "$BWRAP_PROFILE" ] || continue
        in_words "$path" "$dests" || echo "verify-vm checks $path, which MANIFEST doesn't install"
    done
}

out="$(mismatches "${INSTALLED_PROGRAMS[*]}" "${INSTALLED_FILES[*]}")"
[ -z "$out" ] || bad "verify-vm's lists don't match MANIFEST in vm/install-into-target.sh:
$out"

# The comparison catches a file left out, one in the wrong list, and one MANIFEST doesn't install
programs=" ${INSTALLED_PROGRAMS[*]} "
out="$(mismatches "${programs/ \/usr\/local\/bin\/llm-proxy / }" "${INSTALLED_FILES[*]}")"
grep -qxF "INSTALLED_PROGRAMS misses /usr/local/bin/llm-proxy (from llm-proxy, mode 0755)" <<<"$out" ||
    bad "a program left out of INSTALLED_PROGRAMS wasn't caught: $out"
files=" ${INSTALLED_FILES[*]} "
out="$(mismatches "${INSTALLED_PROGRAMS[*]} $LIB_DIR/netrule.py" "${files/ $LIB_DIR\/netrule.py / }")"
grep -qxF "INSTALLED_PROGRAMS has $LIB_DIR/netrule.py, which isn't a program (mode 0644)" <<<"$out" ||
    bad "a file in the wrong list wasn't caught: $out"
out="$(mismatches "${INSTALLED_PROGRAMS[*]}" "${INSTALLED_FILES[*]} /etc/sb-gone.conf")"
grep -qxF "verify-vm checks /etc/sb-gone.conf, which MANIFEST doesn't install" <<<"$out" ||
    bad "a file MANIFEST doesn't install wasn't caught: $out"

# check_install's count: a missing detected.conf, which check_detected warns about, isn't in place.
# The guest agent check after it stops at package_installed, so nothing else is asked.
# shellcheck disable=SC2034,SC2329  # check_install, copied out, reads these and calls these
{
eval "$(sed -n '/^check_install() {$/,/^}$/p' "$VERIFY")"
section() { :; }; pass() { echo "PASS: $*"; }; fail() { echo "FAIL: $*"; }; warn() { echo "WARN: $*"; }
package_installed() { return 1; }
VM_CONF_READ=true PLATFORM_PROBLEM=""
}
mkdir "$T/inst"
: >"$T/inst/prog"; chmod +x "$T/inst/prog"; : >"$T/inst/file"
INSTALLED_PROGRAMS=("$T/inst/prog") INSTALLED_FILES=("$T/inst/file" "$T/inst/detected.conf")
NET_DETECTED="$T/inst/detected.conf"
out="$(check_install)"
[[ "$out" == *"PASS: the install put the sandbox's other 2 files in place"* ]] ||
    bad "check_install counted a missing detected.conf as in place: $out"
: >"$NET_DETECTED"
out="$(check_install)"
[[ "$out" == *"PASS: the install put the sandbox's 3 files in place"$'\n'* ]] || bad "check_install with every file: $out"

[ "$FAILED" -eq 0 ] && echo "install lists: ok"
exit "$FAILED"
