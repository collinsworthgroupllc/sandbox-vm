#!/bin/bash
# Tests the tool sets' table (TOOL_SET_TABLE in host/common.sh) and what setup.sh builds from it: the
# options, --help, the titles, and the names render-seed.py gets. The VM has no copy of
# host/common.sh, so sb-agent's first login and verify-vm keep their own titles: this checks that
# they match the table.
#
# Loads setup.sh's libraries, which only define functions, without calling main, so nothing is
# created or changed. The VM's scripts are only read.

# The libraries, which ShellCheck doesn't follow here, read these variables and call this stub
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
SETUP_CMD=./setup.sh
die() { echo "die: $*"; exit 3; }
SB_AGENT="$REPO_DIR/vm/firstrun/sb-agent.sh"
VERIFY="$REPO_DIR/vm/verify-vm.sh"

[ ${#TOOL_SETS[@]} -gt 0 ] || bad "TOOL_SETS is empty"
[ ${#TOOL_SETS[@]} -eq ${#TOOL_SET_TABLE[@]} ] || bad "TOOL_SETS doesn't have a name for each line of TOOL_SET_TABLE"

help="$(usage)"
options_line="$(grep -- 'optional tool sets for sb-agent$' <<<"$help")"
for tool in "${TOOL_SETS[@]}"; do
    option="$(tool_option "$tool")"

    # --- The option turns the tool set on, and takes no value ---
    got="$(set_defaults; parse_args "$option" >/dev/null 2>&1 || exit 3; printf '%s %s' "${!tool}" "$CREATE_OPTION")"
    [ "$got" = "true $option" ] || bad "$option: $tool and CREATE_OPTION are '$got', wanted 'true $option'"
    out="$( (set_defaults; parse_args "$option=yes") 2>&1)"
    case "$out" in
        *"die: $option takes no value"*) ;;
        *) bad "$option=yes wasn't refused: $out" ;;
    esac

    # --- --help shows it in the options line and in the list of tool sets ---
    case " $options_line " in *" $option "*) ;; *) bad "--help's options line misses $option: $options_line" ;; esac
    grep -q -- "^  $option  *[^ ]" <<<"$help" || bad "--help's list of tool sets misses $option"

    # --- The VM's template has the setting, and so does vm.conf.example ---
    grep -qx "$tool=false" "$REPO_DIR/vm/dev-tools.conf" || bad "vm/dev-tools.conf has no $tool=false line"
    grep -qx "$tool=false" "$REPO_DIR/vm.conf.example" || bad "vm.conf.example has no $tool=false line"

    # --- What sb-agent's login installs: its script, and the same title in the VM ---
    script="dev-tools-$(lowercase "$tool").sh"
    vm_title="$(sed -n "s/^ *$script) *title=\"\([^\"]*\)\" ;;\$/\1/p" "$SB_AGENT")"
    cli_title="$(sed -n "s/^ *check_cli $tool \"\([^\"]*\)\" .*/\1/p" "$VERIFY")"
    if title="$(user_tool_title "$tool")"; then
        [ -f "$REPO_DIR/vm/$script" ] || bad "$tool installs at sb-agent's login, but vm/$script isn't there"
        [ "$vm_title" = "$title" ] || bad "sb-agent.sh calls $script '$vm_title', and setup.sh calls it '$title'"
        [ -z "$cli_title" ] || [ "$cli_title" = "$title" ] ||
            bad "verify-vm calls $tool '$cli_title', and setup.sh calls it '$title'"
    else
        [ ! -f "$REPO_DIR/vm/$script" ] || bad "vm/$script is there, but $tool has no AT LOGIN title in TOOL_SET_TABLE"
        [ -z "$vm_title" ] || bad "sb-agent.sh has a title for $script, but $tool has no AT LOGIN title"
    fi
done

# Each tool set script sb-agent.sh names is one of the table's
while read -r script; do
    [ "$script" = dev-tools-user.sh ] && continue
    tool="$(printf '%s' "${script#dev-tools-}" | sed 's/\.sh$//' | tr '[:lower:]' '[:upper:]')"
    user_tool_title "$tool" >/dev/null || bad "sb-agent.sh has a title for $script, which isn't a tool set's script"
done < <(sed -n 's/^ *\(dev-tools-[a-z0-9-]*\.sh\)).*/\1/p' "$SB_AGENT")

# --- Only the exact option turns a tool set on ---
for option in --Claude --CLAUDE "--claude --codex" --claudes; do
    out="$( (set_defaults; parse_args "$option") 2>&1)"
    case "$out" in
        *"die: Unknown option '$option'"*) ;;
        *) bad "'$option' wasn't refused as an unknown option: $out" ;;
    esac
done

# --- The summary's titles ---
[ "$(tool_title CLAUDE)" = "Claude Code + the Claude desktop app" ] || bad "tool_title CLAUDE is '$(tool_title CLAUDE)'"
[ "$(tool_title GROK)" = "Grok Build" ] || bad "tool_title GROK is '$(tool_title GROK)'"
[ "$(tool_title VSCODE)" = "VS Code" ] || bad "tool_title VSCODE is '$(tool_title VSCODE)'"

# --- --help's lines for a tool set: one per HELP field, lined up ---
grep -qx '  --android    SDKMAN + Java, Android SDK, Android Studio, phone and watch emulators' <<<"$help" ||
    bad "--help's --android line isn't lined up"
grep -qx '               (not on Apple silicon ARM; on an Intel Mac everything but the emulators)' <<<"$help" ||
    bad "--help's second --android line isn't there, or isn't lined up"

# --- render-seed.py reads the tool sets' names from the settings file setup.sh writes ---
set_defaults
parse_args --grok --android
VM_NAME=test VM_HOSTNAME=test GUEST_ARCH=x86_64 HOST_KIND=linux UBUNTU_RELEASE=26.04
SOURCE_ID=xubuntu-desktop SWITCH_TO_XUBUNTU=false TIMEZONE=Etc/UTC VM_CPUS=2 VM_RAM_MIB=4096
VM_DISK_GIB=80 SSH_PUBKEYS=() FW_RULES=() FW_DETECTED=()
write_seed_settings "$T/settings"
python3 -I - "$REPO_DIR" "$T/settings" >"$T/read" <<'EOF' || bad "render-seed.py couldn't read the settings file setup.sh writes"
import importlib.util, os, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("render_seed", os.path.join(sys.argv[1], "host/common/render-seed.py"))
seed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(seed)
single, repeated = seed.read_settings(sys.argv[2])
print(" ".join("%s=%s" % (tool, single[tool]) for tool in seed.tool_sets(single)))
EOF
got="$(cat "$T/read")"
want=""
for tool in "${TOOL_SETS[@]}"; do
    want="${want:+$want }$tool=${!tool}"
done
[ "$got" = "$want" ] || bad "render-seed.py read the tool sets as '$got', wanted '$want'"
case " $want " in *" GROK=true "*" ANDROID=true "*) ;; *) bad "--grok --android didn't turn them on: $want" ;; esac

[ "$FAILED" -eq 0 ] && echo "tool sets: ok"
exit "$FAILED"
