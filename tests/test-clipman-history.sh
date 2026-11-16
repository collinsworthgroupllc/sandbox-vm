#!/bin/bash
# Clipman must keep no clipboard history in sb-agent's account, and verify-vm must say if it could.
#
# Those scripts belong in the VM, so this never runs them. It copies out only the functions named
# below and defines them here, with id, xfconf-query and verify-vm's output helpers replaced by shell
# functions. Nothing outside a temp folder is touched.

# The functions come from an eval, which ShellCheck doesn't follow
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"


# load FILE FUNCTION: defines that function from vm/FILE
load() {
    local body
    body="$(sed -n "/^$2() {\$/,/^}\$/p" "$REPO_DIR/vm/$1")"
    if [ -z "$body" ]; then
        echo "FAILED: $2 isn't in vm/$1"
        exit 1
    fi
    eval "$body"
}

load panel-launchers.sh clipman_history_off
load verify-vm.sh clipman_setting
load verify-vm.sh check_clipman

# --- Turning it off ---
panel_conf() { printf '%s\n' "$*" >>"$T/set"; }

# calls USER: the settings clipman_history_off writes for that account
calls() {
    id() { echo "$AS_USER"; }
    AS_USER="$1"
    : >"$T/set"
    clipman_history_off
    cat "$T/set"
}
for want in '/plugins/clipman/tweaks/inhibit -n -t bool -s true' \
    '/plugins/clipman/settings/save-on-quit -n -t bool -s false'; do
    case "$(calls sb-agent)" in
        *"-p $want"*) ;;
        *) bad "sb-agent's login must set: $want" ;;
    esac
done
[ -z "$(calls sb-admin)" ] || bad "sb-admin's Clipman settings must be left alone"
unset -f id

# --- verify-vm's report ---
section() { :; }
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; }
skip() { echo "SKIP $1"; }
xfconf-query() {
    case "$*" in
        */tweaks/inhibit*) [ -n "$INHIBIT" ] && echo "$INHIBIT" ;;
        */settings/save-on-quit*) [ -n "$SAVE" ] && echo "$SAVE" ;;
    esac
}

LIB_DIR=/usr/local/lib/sandbox-vm
unset XDG_CACHE_HOME XDG_CONFIG_HOME
HOME="$T/home"
SAVED="$HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
mkdir -p "$(dirname "$SAVED")"
HISTORY="$HOME/.cache/xfce4/clipman/textsrc"
mkdir -p "$(dirname "$HISTORY")"

# report DISPLAY INHIBIT SAVE: prints check_clipman's lines
report() {
    DISPLAY="$1" INHIBIT="$2" SAVE="$3"
    export DISPLAY
    check_clipman
}
# counts OUTPUT: how many lines of OUTPUT say PASS, FAIL and SKIP
counts() {
    printf '%s %s %s' "$(printf '%s\n' "$1" | grep -c '^PASS')" \
        "$(printf '%s\n' "$1" | grep -c '^FAIL')" "$(printf '%s\n' "$1" | grep -c '^SKIP')"
}
expect() {
    local label="$1" want="$2" out="$3"
    [ "$(counts "$out")" = "$want" ] || bad "$label: not $want (pass fail skip): $out"
}

expect "history off, nothing saved" "2 0 0" "$(report :0 true false)"
expect "a setting that's wrong" "1 1 0" "$(report :0 false false)"
expect "save-on-quit left on" "1 1 0" "$(report :0 true true)"
expect "settings never written" "1 1 0" "$(report :0 "" "")"

# Over SSH there's no desktop session, so the saved settings are read instead
expect "no desktop, never logged in" "1 1 0" "$(report "" "" "")"
cat >"$SAVED" <<'XML'
<channel name="xfce4-panel" version="1.0">
  <property name="plugins" type="empty">
    <property name="clipman" type="empty">
      <property name="tweaks" type="empty">
        <property name="inhibit" type="bool" value="true"/>
      </property>
      <property name="settings" type="empty">
        <property name="save-on-quit" type="bool" value="false"/>
      </property>
    </property>
  </property>
</channel>
XML
expect "no desktop, settings saved" "2 0 0" "$(report "" "" "")"
sed -i.bak 's/name="inhibit" type="bool" value="true"/name="inhibit" type="bool" value="false"/' "$SAVED"
expect "no desktop, a saved setting that's wrong" "1 1 0" "$(report "" "" "")"

echo 'a password' >"$HISTORY"
expect "a saved history" "1 1 0" "$(report :0 true false)"
case "$(report :0 true false)" in
    *"rm -rf $HOME/.cache/xfce4/clipman"*) ;;
    *) bad "a saved history must say how to delete it" ;;
esac
: >"$HISTORY"
expect "an empty history file" "2 0 0" "$(report :0 true false)"

# --- It runs, as sb-agent ---
sed -n '/^    check_dev_tools$/,/^fi$/p' "$REPO_DIR/vm/verify-vm.sh" | grep -qx '    check_clipman' \
    || bad "verify-vm must run check_clipman as sb-agent"

[ "$FAILED" -eq 0 ] && echo "Clipman history: ok"
exit "$FAILED"
