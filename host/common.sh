# shellcheck shell=bash
# The host side of setup.sh that Linux and macOS share. setup.sh sources this file and runs
# main "$@". This file has the limits every host shares, the backend loader and main; its parts in
# host/common/ have the rest, one job each: helpers.sh, options.sh (and the --config file),
# ubuntu-iso.sh, vm-name.sh, vm-size.sh, agent-firewall.sh (sb-agent's first rules), seed.sh,
# summary.sh, remove.sh, verify.sh (--verify) and create.sh (with the next steps). main sources the
# backend for this host (host/linux.sh or host/mac.sh), which does everything host-specific through
# backend_* functions.
#
# Runs on macOS's /bin/bash 3.2 with BSD tools as well as on Linux's bash 5 with GNU tools, so: no
# associative arrays, mapfile, ${v,,}, namerefs, declare -g or [[ -v ]]; with set -u an empty array
# must be expanded as ${a[@]+"${a[@]}"}; no sed -i, grep -P, readlink -f, stat -c, timeout or nproc.

: "${REPO_DIR:?setup.sh sets REPO_DIR before it sources host/common.sh}"

# Ranges such as [0-9] must mean ASCII: in a UTF-8 locale they also match ², ٣ and é. Only this shell
# changes, as LC_COLLATE isn't exported; LC_ALL would override it, so its value moves to LANG.
if [ -n "${LC_ALL:-}" ]; then export LANG="$LC_ALL"; unset LC_ALL; fi
LC_COLLATE=C

# --- Limits every host shares ---
MIN_CPUS=2
MIN_RAM_MIB=4096            # the installer runs in 4 GiB (Ubuntu recommends 6)
MIN_DISK_GIB=25             # Ubuntu Desktop's documented minimum
DEFAULT_DISK_GIB=80
RAM_RESERVE_MIB=4096        # always left to the host
DISK_RESERVE_GIB=10         # always left free where the VM's disk goes
ISO_ROOM_GIB=5              # room for the installer ISO (3.9–4.8 GiB) where it's downloaded
MAX_DISK_LIMIT_GIB=4096     # the most host/mac/empty-disk.qcow2 can be resized to (one L1 cluster)
# DIGIT, ALNUM, NAME_RE and SANDBOX_KEY, which sandbox-git needs too
# shellcheck source=host/names.sh
. "$REPO_DIR/host/names.sh"
# A whole number (the digits 0-9 only, which bash's arithmetic can read)
NUMBER_RE="^[$DIGIT]+\$"
# The optional tool sets, one line each: NAME|AT LOGIN|APP|HELP, then more HELP lines, if any.
#   NAME      its setting in vm.conf and in the VM's /etc/sb-dev-tools.conf. Its option is
#             --<lowercase NAME>, such as --grok.
#   AT LOGIN  what sb-agent's first desktop login installs for it, in sb-agent's home; or empty.
#             vm/firstrun/sb-agent.sh and verify-vm use the same title (tests/test-tool-sets.sh).
#   APP       the system app the VM's install puts in for it, for sb-agent only; or empty.
#   HELP      what it installs, as --help says it.
# The setup summary shows AT LOGIN + APP. TOOL_SETS has the names, in this order.
TOOL_SET_TABLE=(
    "CLAUDE|Claude Code|the Claude desktop app|Claude Code, and the Claude desktop app, in beta (~640 MB)"
    "CODEX|Codex CLI|the ChatGPT desktop app|OpenAI's Codex CLI, and the ChatGPT desktop app with the Codex app (~1.6 GB)"
    "GROK|Grok Build||Grok Build, xAI's coding agent CLI"
    "VSCODE||VS Code|Visual Studio Code"
    "CURSOR||Cursor|Cursor, the AI code editor"
    "JETBRAINS|JetBrains Toolbox||JetBrains Toolbox, to install WebStorm and other JetBrains IDEs from"
    "ANDROID|Android Studio and SDK||SDKMAN + Java, Android SDK, Android Studio, phone and watch emulators|(not on Apple silicon ARM; on an Intel Mac everything but the emulators)"
)
TOOL_SETS=()
for _row in "${TOOL_SET_TABLE[@]}"; do
    TOOL_SETS+=("${_row%%|*}")
done
unset _row
CDIMAGE="https://cdimage.ubuntu.com"
# Ubuntu's "CD Image Automatic Signing Key (2012)", which signs each release's SHA256SUMS: its
# fingerprint, from https://ubuntu.com/tutorials/how-to-verify-ubuntu
CDIMAGE_SIGNER_FPR="843938DF228D22F7B3742BC0D94AA3F0EFE21092"
# A copy of that key, so the check needs no keyserver. Only a signature by the fingerprint above
# counts, so a changed copy can't pass.
CDIMAGE_KEY_FILE="$REPO_DIR/host/common/ubuntu-cdimage-key.gpg"
# Where this network's public IPv4 address is looked up (the VM's agent-net detect has the same list:
# tests/test-firewall-rules.sh keeps them equal)
PUBLIC_IP_URLS=(https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com)

# The parts, in host/common/: functions and constants only, apart from helpers.sh's colors and
# CLEANUP_PATHS
# shellcheck source=host/common/helpers.sh
. "$REPO_DIR/host/common/helpers.sh"
# shellcheck source=host/common/options.sh
. "$REPO_DIR/host/common/options.sh"
# shellcheck source=host/common/ubuntu-iso.sh
. "$REPO_DIR/host/common/ubuntu-iso.sh"
# shellcheck source=host/common/vm-name.sh
. "$REPO_DIR/host/common/vm-name.sh"
# shellcheck source=host/common/vm-size.sh
. "$REPO_DIR/host/common/vm-size.sh"
# shellcheck source=host/common/agent-firewall.sh
. "$REPO_DIR/host/common/agent-firewall.sh"
# shellcheck source=host/common/seed.sh
. "$REPO_DIR/host/common/seed.sh"
# shellcheck source=host/common/summary.sh
. "$REPO_DIR/host/common/summary.sh"
# shellcheck source=host/common/remove.sh
. "$REPO_DIR/host/common/remove.sh"
# shellcheck source=host/common/verify.sh
. "$REPO_DIR/host/common/verify.sh"
# shellcheck source=host/common/create.sh
. "$REPO_DIR/host/common/create.sh"

# =============================================================================================
# The backend
# =============================================================================================

# The backend file for this host on stdout; fails on a host setup.sh doesn't support
backend_file() {
    case "$(uname -s)" in
      Linux)  echo "$REPO_DIR/host/linux.sh" ;;
      Darwin) echo "$REPO_DIR/host/mac.sh" ;;
      *) return 1 ;;
    esac
}

unsupported_host_text() {
    echo "This host runs $(uname -s); setup.sh supports Linux (Ubuntu or Xubuntu with KVM/libvirt) and macOS (with UTM)."
}

load_backend() {
    local file
    file="$(backend_file)" || die "$(unsupported_host_text)"
    [ -f "$file" ] || die "Missing $file — is this a complete copy of the repo?"
    # The backend is chosen at run time, so shellcheck can't follow it.
    # shellcheck source=/dev/null
    . "$file"
    # The backend's backend_init may set it (see ram_limits)
    RAM_FREE_SOFT=false
    BACKEND_FILES=()
    backend_init
    HOST_OS_DESC="${HOST_OS_DESC:-$(uname -sm)}"
}

# Stops if a file setup.sh runs or copies from the repo is missing (a partial copy of it): host/
# common's, and the backend's BACKEND_FILES (set by its backend_init). Their errors aren't shown,
# only their output checked, so a missing one would otherwise go unnoticed.
check_checkout() {
    local f missing=()
    for f in host/common/render-seed.py host/common/timezone.py host/common/ubuntu-cdimage-key.gpg vm/netrule.py \
             ${BACKEND_FILES[@]+"${BACKEND_FILES[@]}"}; do
        [ -f "$REPO_DIR/$f" ] || missing+=("$f")
    done
    [ ${#missing[@]} -eq 0 ] ||
        die_list "This copy of the repo is missing files setup.sh needs. Restore each with: git -C $(shown_path "$REPO_DIR") checkout -- FILE (or get the repo again)" "${missing[@]}"
}

# =============================================================================================
# main
# =============================================================================================

main() {
    # As run, for "run this" hints; "bash setup.sh" gives a bare name, which a shell would look up
    # on PATH instead
    SETUP_CMD="$0"
    case "$SETUP_CMD" in */*) ;; *) SETUP_CMD="./$SETUP_CMD" ;; esac
    # As typed, for the next steps' command that makes the VM again
    SETUP_ARGS=("$@")
    # As set, before resolve_release turns latest into a version (for create_cmd_named)
    RELEASE_GIVEN="${UBUNTU_RELEASE:-}"
    WARNINGS=()
    set_cleanup_traps

    parse_command_line "$@"
    if [ "$SHOW_HELP" = true ]; then
        usage
        help_host_limits
        exit 0
    fi

    load_backend
    check_checkout
    check_option_combinations
    if [ -n "$REMOVE_NAME" ]; then
        remove_flow
        exit 0
    fi
    if [ -n "$VERIFY_NAME" ]; then
        verify_flow
        exit 0
    fi

    PROBLEMS=()
    backend_preconditions
    check_signature_tool
    [ ${#PROBLEMS[@]} -eq 0 ] \
        || die_list "This host isn't ready to create the VM; fix these, then run setup.sh again:" "${PROBLEMS[@]}"

    resolve_release
    choose_name
    backend_host_facts
    size_vm
    check_tools
    backend_network_check
    detect_firewall
    find_ssh_keys
    detect_timezone /etc/localtime /etc/timezone
    show_summary

    if [ "$DRY_RUN" = true ]; then
        dry_run
        exit 0
    fi
    confirm_create
    create_vm
}
