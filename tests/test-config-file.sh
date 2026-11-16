#!/bin/bash
# Tests setup.sh's config file parser (read_config in host/common/options.sh), and that options on
# the command line override it.
#
# Loads setup.sh's libraries, which only define functions, without calling main, so nothing is created
# or changed.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stubs,
# and the single quotes hold text that must stay unexpanded
# shellcheck disable=SC2016,SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
SETUP_CMD=./setup.sh
HOST_KIND=linux
die() { echo "die: $*"; exit 3; }

# value VAR CONFIG_TEXT [ARGS...]: VAR after reading CONFIG_TEXT as a config file, then ARGS
value() {
    local var="$1" text="$2"
    shift 2
    printf '%b' "$text" >"$T/conf"
    (
        parse_command_line --config "$T/conf" "$@" >"$T/out" 2>&1 || exit 3
        printf '%s' "${!var-unset}"
    )
}

# gives NAME VAR WANT CONFIG_TEXT [ARGS...]: the config must leave VAR set to WANT
gives() {
    local name="$1" var="$2" want="$3" got
    shift 3
    got="$(value "$var" "$@")"
    [ "$got" = "$want" ] || bad "$name: $var is '$got', wanted '$want'"
}

# refuses NAME TEXT CONFIG_TEXT: the config must be refused, saying TEXT
refuses() {
    local out
    printf '%b' "$3" >"$T/conf"
    if out="$( (parse_command_line --config "$T/conf") 2>&1)"; then
        bad "$1: wasn't refused"
    else
        case "$out" in
            *"$2"*) ;;
            *) bad "$1: wanted \"$2\", got: $out" ;;
        esac
    fi
}

# --- Reading lines ---
gives "a plain setting" NETWORK_MODE bridged 'NETWORK=bridged\n'
gives "spaces around =" NETWORK_MODE bridged '  NETWORK  =  bridged  \n'
gives "double quotes" OPT_NAME dev 'NAME="dev"\n'
gives "single quotes" OPT_NAME dev "NAME='dev'\n"
gives "a comment line" OPT_NAME dev '# NAME=wrong\nNAME=dev\n'
gives "a comment after a value" OPT_NAME dev 'NAME=dev # not this\n'
gives "blank lines" OPT_NAME dev '\n\n   \nNAME=dev\n'
gives "Windows line endings" OPT_NAME dev 'NAME=dev\r\n'
gives "no newline at the end" OPT_NAME dev 'NAME=dev'
gives "the last line wins" OPT_NAME two 'NAME=one\nNAME=two\n'
gives "an empty value keeps the default" NETWORK_MODE nat 'NETWORK=\n'
gives "booleans in any case" CLIPBOARD false 'CLIPBOARD=FALSE\n'
gives "sound off" SOUND false 'SOUND=false\n'
gives "sound on by default" SOUND true 'NAME=dev\n'
gives "a tool set" CLAUDE true 'CLAUDE=true\n'
gives "tool sets are off by default" CLAUDE false ''

# --- Each kind of setting ---
gives "MEMORY" OPT_MEMORY 16G 'MEMORY=16G\n'
gives "DISK" OPT_DISK 120G 'DISK=120G\n'
gives "DNS" DNS_SERVERS "1.1.1.1 1.0.0.1" 'DNS=1.1.1.1,1.0.0.1\n'
gives "DNS with a port" DNS_SERVERS "192.168.64.1:5300" 'DNS=192.168.64.1:5300\n'
gives "IPv6 DNS" DNS_SERVERS "2606:4700:4700::1111 [fd00::5]:53" 'DNS=2606:4700:4700::1111 [fd00::5]:53\n'
gives "ALLOW" ALLOW_RULES "10.20.1.5:8443" 'ALLOW=10.20.1.5:8443\n'
gives "BLOCK" BLOCK_RULES "203.0.113.7" 'BLOCK=203.0.113.7\n'
gives "STORAGE expands ~" OPT_STORAGE "$HOME/vms" 'STORAGE=~/vms\n'

ALLOW_COUNT="$(printf 'ALLOW=10.0.0.1:1\nALLOW=10.0.0.2:2\n' >"$T/conf"
    (parse_command_line --config "$T/conf" >/dev/null 2>&1; echo "${#ALLOW_RULES[@]}"))"
[ "$ALLOW_COUNT" = 2 ] || bad "ALLOW lines should add up, got $ALLOW_COUNT"

# --- Options override the file ---
gives "an option over the file" OPT_NAME fromoption 'NAME=fromfile\n' -n fromoption
gives "--no-clipboard over the file" CLIPBOARD false 'CLIPBOARD=true\n' --no-clipboard
gives "--no-sound over the file" SOUND false 'SOUND=true\n' --no-sound
gives "--network over the file" NETWORK_MODE nat 'NETWORK=bridged\n' --network nat
for tool in "${TOOL_SETS[@]}"; do
    gives "$(tool_option "$tool") over the file" "$tool" true "$tool=false\n" "$(tool_option "$tool")"
done

# --- What it refuses ---
refuses "an unknown setting" "unknown setting 'NAM'" 'NAM=dev\n'
refuses "an unknown setting with no value" "unknown setting 'NAM'" 'NAM=\n'
refuses "a lowercase setting" "unknown setting 'name'" 'name=dev\n'
refuses "a line with no =" "expected KEY=VALUE" 'NAME dev\n'
refuses "the line number" "line 3" '# one\nNAME=dev\nbroken\n'
refuses "a bad boolean" "must be true or false" 'CLIPBOARD=maybe\n'
refuses "a bad tool set" "must be true or false" 'CLAUDE=yes\n'
refuses "a bad network" "must be nat or bridged" 'NETWORK=wifi\n'
refuses "settings from earlier versions" "unknown setting 'MEMORY_GB'" 'MEMORY_GB=16\n'
refuses "bad DNS" "isn't an IP address" 'DNS=one.one.one.one\n'
# Only the right characters: render-seed.py would refuse these after you confirm
for dns in 1.1.1 999.1.1.1 1.1.1.1:0 1.1.1.1:65536 '[::1]:0' '[1.1.1.1]:53' '1.1.1.1:53:53' 'fe80::1%eth0'; do
    refuses "DNS $dns" "'$dns' isn't an IP address" "DNS=1.0.0.1,$dns\n"
done
refuses "shell in a setting's name" "unknown setting" '$(touch x)=1\n'

# A value is only ever text: nothing in the file runs
printf 'NAME=$(touch %s/ran)\nBRIDGE=`touch %s/ran`\n' "$T" "$T" >"$T/conf"
(parse_command_line --config "$T/conf") >/dev/null 2>&1
[ ! -e "$T/ran" ] || bad "a value in the config file ran as a command"

out="$( (parse_command_line --config "$T/none") 2>&1)"
case "$out" in
    *"not found"*) ;;
    *) bad "a missing config file: got: $out" ;;
esac

# A hint names setup.sh as it was run, quoted, so a path with a space pastes
out="$( (SETUP_CMD="./my vms/setup.sh"; parse_command_line --no-such-option) 2>&1)"
case "$out" in
  *"see './my vms/setup.sh' --help"*) ;;
  *) bad "a hint doesn't quote setup.sh's path: $out" ;;
esac

[ "$FAILED" -eq 0 ] && echo "config file: ok"
exit "$FAILED"
