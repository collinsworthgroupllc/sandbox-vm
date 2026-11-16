#!/bin/bash
# Ubuntu has two su programs, util-linux's and sudo-rs's (su-rs), and both must be locked to root and
# the sudo group. system-setup.sh must lock each one verify-vm checks, and verify-vm's check must pass
# only when every one of them is root:sudo 4750. Other copies, such as the core24 snap's, are refused
# by a pam_wheel line in /etc/pam.d/su: system-setup.sh must add the line verify-vm checks for.
#
# Nothing here runs a VM script. system-setup.sh is only read. verify-vm's check is copied out and run
# with stat and its report helpers replaced, on files in a temp folder.

# The copied checks call the stand-ins and read SU_PAM_LINE and ME, and one grep looks for a
# literal ${...}
# shellcheck disable=SC2016,SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"
SETUP="$REPO_DIR/vm/system-setup.sh"

# --- The same su programs in both scripts ---
line="$(grep -E '^SU_PROGRAMS=\(' "$VERIFY")"
if ! [[ "$line" =~ ^SU_PROGRAMS=\(([/a-z0-9_-]+( [/a-z0-9_-]+)*)\)$ ]]; then
    echo "FAILED: couldn't read SU_PROGRAMS in verify-vm"
    exit 1
fi
read -r -a checked <<<"${BASH_REMATCH[1]}"
[ "${checked[0]}" = /usr/bin/su ] || bad "verify-vm's first su program isn't /usr/bin/su, which must be there"
case " ${checked[*]} " in
    *" /usr/lib/cargo/bin/su "*) ;;
    *) bad "verify-vm doesn't check sudo-rs's su (/usr/lib/cargo/bin/su)" ;;
esac
grep -Fq 'check_su "${SU_PROGRAMS[@]}"' "$VERIFY" || bad "verify-vm doesn't run check_su on SU_PROGRAMS"

# Each path system-setup.sh gives root:sudo 4750, in order
locked="$(grep -E '^ *dpkg-statoverride --update --force-statoverride-add --add root sudo 4750 ' "$SETUP" \
    | awk '{ print $NF }' | tr '\n' ' ')"
[ "$locked" = "${checked[*]} " ] \
    || bad "system-setup.sh locks '${locked% }' to root:sudo 4750, but verify-vm checks '${checked[*]}'"

# --- The pam_wheel line, for every other su (such as the core24 snap's) ---
want="$(sed -n "s/^SU_PAM_LINE='\(.*\)'\$/\1/p" "$VERIFY")"
fn="$(sed -n -e '/^lock_su_pam() {$/,/^}$/p' "$SETUP")"
if [ -z "$want" ] || [ -z "$fn" ]; then
    echo "FAILED: couldn't find SU_PAM_LINE in verify-vm or lock_su_pam in system-setup.sh"
    exit 1
fi
grep -qx 'lock_su_pam /etc/pam.d/su' "$SETUP" || bad "system-setup.sh doesn't run lock_su_pam on /etc/pam.d/su"
grep -qx '    check_su_pam /etc/pam.d/su' "$VERIFY" || bad "verify-vm doesn't run check_su_pam on /etc/pam.d/su"
eval "$fn"
# Ubuntu 26.04's /etc/pam.d/su, without its comments
printf '%s\n' 'auth       sufficient pam_rootok.so' 'session       required   pam_env.so readenv=1' \
    '@include common-auth' '@include common-account' '@include common-session' >"$T/pam-su"
lock_su_pam "$T/pam-su" 2>/dev/null || bad "lock_su_pam failed on Ubuntu's file"
[ "$(sed -n 2p "$T/pam-su")" = "$want" ] || bad "lock_su_pam didn't put verify-vm's line right after pam_rootok: $(cat "$T/pam-su")"
lock_su_pam "$T/pam-su" 2>/dev/null || bad "lock_su_pam failed the second time"
[ "$(grep -cxF "$want" "$T/pam-su")" -eq 1 ] || bad "lock_su_pam added the line twice"
printf '%s\n' '@include common-auth' >"$T/pam-other"
lock_su_pam "$T/pam-other" 2>/dev/null && bad "lock_su_pam succeeded on a file with no pam_rootok line"

# --- verify-vm's verdict ---
fn="$(sed -n -e '/^check_su() {$/,/^}$/p' "$VERIFY")"
if [ -z "$fn" ]; then
    echo "FAILED: couldn't find check_su in verify-vm"
    exit 1
fi
eval "$fn"
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; }
# Each stand-in file holds the owner and mode that stat would print for it
stat() { local file="${!#}"; [ -e "$file" ] && cat "$file"; }

# verdict SU SU_RS: what check_su says, given each program's "OWNER:GROUP MODE", or - for missing
verdict() {
    rm -f "$T/su" "$T/su-rs"
    [ "$1" = - ] || echo "$1" >"$T/su"
    [ "$2" = - ] || echo "$2" >"$T/su-rs"
    check_su "$T/su" "$T/su-rs"
}

# expect NAME WANT SU SU_RS: WANT is pass, or the stand-ins check_su must name as open
expect() {
    local name="$1" want="$2" out
    out="$(verdict "$3" "$4")"
    if [ "$want" = pass ]; then
        if [ "$(grep -c '^PASS' <<<"$out")" -ne 1 ] || grep -q '^FAIL' <<<"$out"; then
            bad "$name: expected one PASS and no FAIL, got: $out"
        fi
        return
    fi
    grep -q '^PASS' <<<"$out" && bad "$name: passed, though $want is open"
    local f
    for f in $want; do
        grep -Fq "FAIL: $T/$f is " <<<"$out" || bad "$name: no FAIL for $f, got: $out"
        grep -Fq "add root sudo 4750 $T/$f)" <<<"$out" || bad "$name: the fix for $f doesn't name it"
    done
    [ "$(grep -c '^FAIL' <<<"$out")" -eq "$(wc -w <<<"$want")" ] || bad "$name: wrong number of FAILs: $out"
}

expect "both locked" pass "root:sudo 4750" "root:sudo 4750"
expect "sudo-rs not installed" pass "root:sudo 4750" -
expect "su-rs open, as Ubuntu ships it" su-rs "root:sudo 4750" "root:root 4755"
expect "su open" su "root:root 4755" "root:sudo 4750"
expect "both open" "su su-rs" "root:root 4755" "root:root 4755"

# check_su_pam, in sb-admin's run (sb-agent's also runs the snaps' su, which needs a VM)
fn="$(sed -n -e '/^check_su_pam() {$/,/^}$/p' "$VERIFY")"
[ -n "$fn" ] || bad "couldn't find check_su_pam in verify-vm"
eval "$fn"
SU_PAM_LINE="$want" ME=sb-admin
out="$(check_su_pam "$T/pam-su")"
case "$out" in "PASS: "*) ;; *) bad "check_su_pam: the locked file didn't pass: $out" ;; esac
out="$(check_su_pam "$T/pam-other")"
case "$out" in "FAIL: "*) ;; *) bad "check_su_pam: a file without the line didn't fail: $out" ;; esac
expect "su-rs in the sudo group, but anyone can run it" su-rs "root:sudo 4750" "root:sudo 4755"
expect "util-linux's su missing" su - "root:sudo 4750"
grep -Fq "FAIL: $T/su is missing" <<<"$(verdict - "root:sudo 4750")" || bad "a missing su isn't called missing"

[ "$FAILED" -eq 0 ] && echo "su lock: ok"
exit "$FAILED"
