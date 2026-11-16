#!/bin/bash
# verify-vm's app checks, fed good and bad states: that sb-admin's first-run setup removed
# Thunderbird and has the Firefox snap; that each AI app is installed and only sb-agent can run it, from its folder or its
# commands, and that sb-admin's menu hides it; and that bubblewrap's sandboxes work.
#
# verify-vm belongs in the VM, so this copies out only these functions and runs them with stand-ins
# for snap, dpkg, stat, sudo and bwrap. The files they look at are in a temp folder, in place of
# /usr/bin, /snap/bin, /etc/apt and /etc/apparmor.d.

# The copied-out functions, which ShellCheck doesn't follow, call these and read these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"

for name in in_list package_state package_installed package_on_disk check_firstrun check_app \
    check_restricted check_hidden check_commands loaded_profiles check_sandboxes; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$VERIFY")"
    if [ -z "$fn" ]; then
        bad "verify-vm has no $name"
    else
        # Only defines the function, with the paths it looks at moved into $T
        fn="${fn//\/usr\/bin\//$T/usr/bin/}"
        fn="${fn//\/snap\/bin\//$T/snap/bin/}"
        fn="${fn//\/etc\/apt\//$T/apt/}"
        eval "${fn//\/etc\/apparmor.d\/disable\//$T/disable/}"
    fi
done
if [ "$FAILED" -ne 0 ]; then
    exit 1
fi

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; }
warn() { echo "WARN: $1"; }
skip() { echo "SKIP: $1"; }
section() { :; }

# says WANT TEXT GOT: GOT must have a line that starts with WANT (PASS, FAIL, WARN or SKIP) and
# contains TEXT
says() {
    local want="$1" text="$2" got="$3"
    grep -- "^$want: " <<< "$got" | grep -qF -- "$text" ||
        bad "wanted $want with \"$text\", got: ${got:-nothing}"
}

# dpkg-query gives each package's state as STATE (installed unless set), and version 1.0
STATE=installed
dpkg-query() {
    # shellcheck disable=SC2016  # dpkg-query's format, not the shell's
    case "$3" in
        '${db:Status-Status}') printf '%s' "$STATE" ;;
        *) echo 1.0 ;;
    esac
}

# --- sb-admin's first-run setup: Thunderbird ---
# snap list prints SNAPS and exits with SNAP_RC. snap list NAME fails both for a snap that isn't
# there and when snapd doesn't answer (SNAP_RC isn't 0), as the real one does.
ME=sb-agent LIB_DIR="$T"
SNAP_RC=0
snap() {
    [ "$1" = list ] || return 1
    [ "$SNAP_RC" -eq 0 ] || return "$SNAP_RC"
    if [ $# -eq 1 ]; then
        printf '%s\n' "$SNAPS"
    else
        awk -v name="$2" 'NR > 1 && $1 == name { found = 1 } END { exit !found }' <<< "$SNAPS"
    fi
}
thunderbird() { check_firstrun | grep -i thunderbird; }
SNAPS='Name         Version  Rev  Tracking       Publisher  Notes
firefox      140.0    6000 latest/stable  mozilla**  -'
says PASS "Thunderbird is removed" "$(thunderbird)"
SNAPS="$SNAPS
thunderbird  140.0    700  latest/stable  canonical**  -"
says FAIL "Thunderbird snap is still here" "$(thunderbird)"
# snapd not answering isn't the same as Thunderbird being gone
SNAPS="" SNAP_RC=1
says WARN "couldn't tell whether the Thunderbird snap is removed" "$(thunderbird)"

# --- Firefox: the snap, with its /snap/bin/firefox ---
firefox() { check_firstrun | grep -i firefox; }
SNAP_RC=0 SNAPS='Name         Version  Rev  Tracking       Publisher  Notes
firefox      140.0    6000 latest/stable  mozilla**  -'
mkdir -p "$T/snap/bin"
printf '#!/bin/sh\n' >"$T/snap/bin/firefox"
chmod +x "$T/snap/bin/firefox"
says PASS "Firefox 140.0 (snap)" "$(firefox)"
rm "$T/snap/bin/firefox"
says FAIL "the Firefox snap is installed but has no " "$(firefox)"
SNAPS='Name         Version  Rev  Tracking       Publisher  Notes'
says FAIL "the Firefox snap isn't installed" "$(firefox)"
# snapd not answering isn't the same as Firefox being gone
SNAPS="" SNAP_RC=1
says WARN "couldn't tell whether the Firefox snap is installed" "$(firefox)"

# --- An AI app: installed, with its vendor's repository ---
TOOLS_CONF="$T/sb-dev-tools.conf"
mkdir -p "$T/apt/sources.list.d"
app() { check_app CODE code "VS Code" vscode; }
CODE=false STATE=""
says SKIP "VS Code is off" "$(app)"
app >/dev/null && bad "check_app went on to check an app that's off and not installed"
STATE=unpacked
says SKIP "but it's installed: checking it's only for sb-agent" "$(app)"
app >/dev/null || bad "check_app didn't go on to check an app that's off but on disk"
CODE=true STATE=""
says FAIL "VS Code isn't installed" "$(app)"
STATE=half-configured
says FAIL "only partly installed (dpkg state: half-configured)" "$(app)"
app >/dev/null || bad "check_app didn't go on to check a partly installed app, which may still run"
STATE=installed
says WARN "its apt repository isn't" "$(app)"
: >"$T/apt/sources.list.d/vscode.sources"
says PASS "VS Code 1.0, updated from its vendor's apt repository" "$(app)"

# --- Only sb-agent can run it: its folder ---
# dpkg-statoverride lists OVERRIDES; dpkg -L lists the package's FILES; stat gives each folder's
# owner and mode as DIR_MODE; id -nG gives this login's groups as MY_GROUPS
DIR="$T/opt/app"
mkdir -p "$DIR" "$T/usr/bin"
FILES="$DIR
/usr/share/applications/code.desktop"
OVERRIDES="root sb-agent 750 $DIR"
DIR_MODE="root:sb-agent 750" MY_GROUPS="sb-admin sudo"
dpkg-statoverride() { printf '%s\n' "$OVERRIDES"; }
dpkg() { [ "$1" = -L ] && printf '%s\n' "$FILES"; }
stat() { echo "$DIR_MODE"; }
id() { echo "$MY_GROUPS"; }
restricted() { check_restricted code "VS Code"; }

# DIR opens for this test, so here it stands for a folder sb-admin can open
ME=sb-admin
says FAIL "sb-admin can open $DIR, so it can run VS Code" "$(restricted)"
says FAIL "an ACL may let sb-admin in" "$(restricted)"
MY_GROUPS="sb-admin sudo sb-agent"
says FAIL "this login has the sb-agent group" "$(restricted)"
MY_GROUPS="sb-admin sudo"
ME=sb-agent
says PASS "sb-agent can run VS Code ($DIR is root:sb-agent 750)" "$(restricted)"
ME=root
says PASS "VS Code is only for sb-agent" "$(restricted)"
ME=sb-admin
DIR_MODE="root:root 755"
says FAIL "$DIR is 'root:root 755', not root:sb-agent 750" "$(restricted)"
DIR_MODE="root:sb-agent 750"
OVERRIDES="root sb-agent 750 /opt/other-app"
says FAIL "VS Code isn't restricted to sb-agent: no dpkg-statoverride" "$(restricted)"
OVERRIDES="root root 750 $DIR"
says FAIL "VS Code isn't restricted to sb-agent: no dpkg-statoverride" "$(restricted)"
OVERRIDES="root sb-agent 750 $DIR"
chmod 000 "$DIR"
if [ ! -x "$DIR" ]; then
    ME=sb-admin
    says PASS "sb-admin can't run VS Code ($DIR is only for sb-agent)" "$(restricted)"
    ME=sb-agent
    says FAIL "sb-agent can't open $DIR, so it can't run VS Code" "$(restricted)"
fi
chmod 755 "$DIR"

# --- Only sb-agent can run it: its commands ---
# A command that runs for this test stands for one sb-admin can run; one that doesn't, for one that
# leads into the closed folder
commands() { check_commands "VS Code" code copilot; }
printf '#!/bin/sh\n' >"$T/usr/bin/code"
chmod 755 "$T/usr/bin/code"
ME=sb-admin FOLDER_FAILED=false
says FAIL "sb-admin can run $T/usr/bin/code (VS Code), which is meant for sb-agent only: it doesn't lead into" "$(commands)"
FOLDER_FAILED=true
says FAIL "see the check of VS Code's folder above" "$(commands)"
chmod 644 "$T/usr/bin/code"
says PASS "sb-admin can't run $T/usr/bin/code (VS Code is only for sb-agent)" "$(commands)"
ME=sb-agent
says FAIL "sb-agent can't run $T/usr/bin/code" "$(commands)"
chmod 755 "$T/usr/bin/code"
says PASS "sb-agent can run $T/usr/bin/code" "$(commands)"
grep -q copilot <<< "$(commands)" && bad "check_commands checked a command that isn't installed"

# --- sb-admin's menu hides it ---
HOME="$T/home"
mkdir -p "$HOME/.local/share/applications"
says FAIL "VS Code shows in sb-admin's menu: code.desktop" "$(check_hidden code "VS Code")"
printf '[Desktop Entry]\nHidden=true\n' >"$HOME/.local/share/applications/code.desktop"
says PASS "VS Code is hidden from sb-admin's menu: code.desktop" "$(check_hidden code "VS Code")"

# --- Agent sandboxes: bubblewrap ---
# APPARMOR_PROFILES is what AppArmor has loaded, readable as root only (sudo cat) when it's missing
# here; bwrap fails with BWRAP_ERROR unless it's empty
mkdir -p "$T/apparmor" "$T/disable"
BWRAP_PROFILE="$T/apparmor/bwrap" SHIPPED_BWRAP_PROFILE="$T/apparmor/bwrap-userns-restrict"
APPARMOR_PROFILES="$T/profiles"
printf 'profile bwrap /usr/bin/bwrap flags=(unconfined) {\n  userns,\n}\n' >"$BWRAP_PROFILE"
: >"$SHIPPED_BWRAP_PROFILE"
ln -s "$SHIPPED_BWRAP_PROFILE" "$T/disable/bwrap-userns-restrict"
printf 'bwrap (unconfined)\nfirefox (enforce)\n' >"$APPARMOR_PROFILES"
printf '#!/bin/sh\n' >"$T/usr/bin/bwrap"
chmod 755 "$T/usr/bin/bwrap"
BWRAP_ERROR="" SUDO_OK=true
bwrap() { [ -z "$BWRAP_ERROR" ] || { echo "$BWRAP_ERROR" >&2; return 1; }; }
sudo() {
    [ "$SUDO_OK" = true ] && [ "$*" = "-n cat $T/root-profiles" ] && cat "$T/root-profiles"
}
ME=sb-agent
out="$(check_sandboxes)"
says PASS "lets bubblewrap set up user namespaces" "$out"
says PASS "bwrap-userns-restrict profile is turned off" "$out"
says PASS "AppArmor has our bwrap profile loaded" "$out"
says PASS "can set up a user namespace inside theirs" "$out"
if grep -q '^FAIL' <<< "$out"; then bad "a good sandbox setup failed: $out"; fi

BWRAP_ERROR="bwrap: setting up uid map: Permission denied"
says FAIL "can't set up a user namespace inside theirs (Permission denied)" "$(check_sandboxes)"
BWRAP_ERROR=""
printf 'bwrap (enforce)\n' >"$APPARMOR_PROFILES"
says FAIL "the loaded bwrap profile is in (enforce) mode" "$(check_sandboxes)"
printf 'firefox (enforce)\n' >"$APPARMOR_PROFILES"
says FAIL "no bwrap profile is loaded" "$(check_sandboxes)"
# Only root can read what's loaded: sb-admin's sudo, or a skip
mv "$APPARMOR_PROFILES" "$T/root-profiles"
APPARMOR_PROFILES="$T/root-profiles-moved"
says SKIP "the loaded bwrap profile (needs root: checked as sb-admin, with sudo)" "$(check_sandboxes)"
ME=sb-admin SUDO_OK=false
says SKIP "the loaded bwrap profile (needs root: run sudo -v, then this again)" "$(check_sandboxes)"
APPARMOR_PROFILES="$T/root-profiles" SUDO_OK=true
printf 'bwrap (unconfined)\n' >"$T/root-profiles"
says PASS "AppArmor has our bwrap profile loaded" "$(check_sandboxes)"
ME=sb-agent
rm "$T/disable/bwrap-userns-restrict"
says FAIL "bwrap-userns-restrict profile isn't turned off" "$(check_sandboxes)"
rm "$SHIPPED_BWRAP_PROFILE"
says SKIP "isn't installed (nothing to turn off)" "$(check_sandboxes)"
printf 'profile bwrap /usr/bin/bwrap flags=(unconfined) {\n}\n' >"$BWRAP_PROFILE"
says FAIL "doesn't allow user namespaces" "$(check_sandboxes)"
rm "$BWRAP_PROFILE"
says FAIL "is missing or doesn't allow user namespaces" "$(check_sandboxes)"
rm "$T/usr/bin/bwrap"
says FAIL "bubblewrap isn't installed" "$(check_sandboxes)"

[ "$FAILED" -eq 0 ] && echo "verify-vm apps: ok"
exit "$FAILED"
