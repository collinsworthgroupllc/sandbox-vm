# shellcheck shell=bash
# The command line and the --config file: usage, defaults, parsing, and the tool sets.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

usage() {
    local me
    me="$(setup_cmd)"
    cat <<EOF
Usage: $me [options]           create a sandbox VM
       $me --remove NAME       delete a sandbox VM made by setup.sh (you type its name to confirm)
       $me --verify NAME       check a running VM from this host, as sb-admin and as sb-agent
       $me --help              options, plus this host's defaults and limits

  -n, --name NAME          VM name (default: the first unused xubuntu<YY>-sb<N>, e.g. xubuntu26-sb2)
  -c, --cpus N             virtual CPUs   (default: 3/4 of the host's CPUs; lowered to fit)
  -m, --memory SIZE        memory, e.g. 16G or 8192M (default: 1/2 of the host's RAM; lowered to fit)
  -d, --disk SIZE          disk, e.g. 80G or 1T (default: 80G; lowered to fit)
      --network nat|bridged   default nat
      --bridge NAME        bridged on Linux: the host bridge to use (default: the only usable one)
                           bridged on Mac: the interface, e.g. en0 (default: the default route's interface)
      --no-clipboard       turn off clipboard sharing between host and VM
      --no-sound           no sound card: no sound from the VM, and no use of the host's
                           microphone (on by default, so you can talk to AI apps)
      --no-3d              turn off 3D acceleration on a Linux host (a Mac VM has none). It helps
                           WebGL, but lets code in the VM reach the host's graphics stack
      --no-signature-check   don't check Ubuntu's signature on the ISO's checksums, which then
                           rest on HTTPS alone (not recommended)
      --dns ADDR[,ADDR]    DNS servers for the installer and the VM instead of the network's, for a
                           VPN that stops the VM's DNS answering (docs/dns.md). Each an IP address,
                           IPV4:PORT or [IPV6]:PORT: e.g. 1.1.1.1,1.0.0.1, or 192.168.64.1:5300 for
                           host/mac/dns-forwarder.sh
      --allow RULE         let sb-agent reach RULE through its firewall; repeatable. RULE is a network
                           (10.20.0.0/16, 10.20.1.5) or ADDRESS:PORT[/udp] (10.20.1.5:8443, [fd00::5]:8443/udp)
      --block RULE         keep sb-agent off RULE too, e.g. your router's real public address when a
                           VPN carries all of this host's traffic, or its own IPv6 address with
                           bridged networking or on a Mac (docs/firewall.md); repeatable
      $(tool_options)   optional tool sets for sb-agent
      --config FILE        read settings from FILE (see vm.conf.example); options override it
      --storage DIR        Linux: folder for the VM's disk, seed and log (default /mnt/<NAME>)
  -y, --yes                create without asking for confirmation
      --emulators          with --verify: sb-agent's run also boots each Android emulator headless
                           (a few minutes each)
      --dry-run            check everything and show what would be done: no sudo, no ISO download, no
                           changes. It makes small online lookups (cdimage and public IP services)
  -h, --help               this help, plus this host's defaults and limits

Environment: UBUNTU_RELEASE=latest (default) or an LTS version such as 26.04.1.

Tool sets, installed for sb-agent only (sb-admin can't run the AI apps):
$(tool_help)

SIZE is a whole number with an optional M, G or T (binary: G means GiB); a bare number means G. The
disk must be a whole number of GiB. A setting over this host's limits stops setup.sh before anything
is downloaded or changed.

nat (the default) reaches the network through this host, including its VPN and filtering; bridged
joins the LAN directly, skipping both. Either way sb-agent's firewall keeps it away from private
networks, this host's LAN and this network's public address, except what you --allow. With NAT and
a VPN that carries all traffic, the address found is the VPN's: --block your router's own. With
bridged networking, or on a Mac with IPv6, the router's own public IPv6 address isn't blocked:
--block it too (docs/firewall.md, "The router's IPv6 address").
EOF
}

# The settings, before the config file and the options are read
set_defaults() {
    local tool
    OPT_NAME=""; OPT_CPUS=""; OPT_MEMORY=""; OPT_DISK=""; OPT_BRIDGE=""; OPT_STORAGE=""; OPT_CONFIG=""
    # How each setting was given, for messages: "--cpus 12" or "CPUS=12 (in my.conf line 3)"
    CPUS_SHOWN=""; MEMORY_SHOWN=""; DISK_SHOWN=""; BRIDGE_SHOWN=""; STORAGE_SHOWN=""
    # Where NAME was set in the config file ("NAME in my.conf line 2"); empty for -n
    NAME_WHERE=""
    NETWORK_MODE=nat
    CLIPBOARD=true
    SOUND=true
    GPU_ACCEL=true
    SIGNATURE_CHECK=true
    DNS_SERVERS=""
    ALLOW_RULES=(); ALLOW_SHOWN=()
    BLOCK_RULES=(); BLOCK_SHOWN=()
    for tool in "${TOOL_SETS[@]}"; do
        printf -v "$tool" '%s' false
    done
    ASSUME_YES=false; DRY_RUN=false; SHOW_HELP=false; REMOVE_NAME=""; VERIFY_NAME=""
    VERIFY_EMULATORS=false
    # The first option that only makes sense when creating a VM (--remove refuses them)
    CREATE_OPTION=""
}

# set_network VALUE SHOWN: NETWORK_MODE from --network or NETWORK=
set_network() {
    case "$(lowercase "$1")" in
      nat)     NETWORK_MODE=nat ;;
      bridged) NETWORK_MODE=bridged ;;
      *) die "$2 must be nat or bridged, not '$1'." ;;
    esac
}

# set_dns VALUE SHOWN: DNS_SERVERS (separated by spaces) from --dns or DNS=, servers separated by
# commas or spaces, each an IP address, IPV4:PORT or [IPV6]:PORT (resolved.conf's DNS= form).
# render-seed.py --check-dns checks each one, and render-seed.py checks them again in the seed.
set_dns() {
    local a addrs list="" rc
    IFS=', ' read -r -a addrs <<< "$1"
    for a in ${addrs[@]+"${addrs[@]}"}; do
        [ -n "$a" ] || continue
        rc=0
        python3 -I "$REPO_DIR/host/common/render-seed.py" --check-dns "$a" 2>/dev/null || rc=$?
        case "$rc" in
          0) list="${list:+$list }$a" ;;
          4) die "$2: '$a' isn't an IP address, IPV4:PORT or [IPV6]:PORT. E.g. --dns 1.1.1.1,1.0.0.1 or --dns 192.168.64.1:5300." ;;
          *) die "Couldn't check $2: python3 didn't run. setup.sh needs python3 (3.9 or newer)." ;;
        esac
    done
    [ -n "$list" ] || die "$2 needs at least one DNS server, e.g. 1.1.1.1."
    DNS_SERVERS="$list"
}

# check_bool VALUE SHOWN: stops unless VALUE is true or false (in any case)
check_bool() {
    case "$(lowercase "$1")" in
      true|false) ;;
      *) die "$2 must be true or false, not '$1'." ;;
    esac
}

# parse_args ARGS...: the command line. --opt VALUE and --opt=VALUE both work; a repeated option
# keeps its last value, except --allow and --block, which add a rule each time.
parse_args() {
    local opt val has_val tool
    while [ $# -gt 0 ]; do
        opt="$1"; val=""; has_val=false
        case "$opt" in
          --*=*) opt="${1%%=*}"; val="${1#*=}"; has_val=true ;;
        esac
        if tool="$(option_tool "$opt")"; then
            [ "$has_val" = false ] || die "$opt takes no value — see $(setup_cmd) --help."
            printf -v "$tool" '%s' true
            CREATE_OPTION="${CREATE_OPTION:-$opt}"
            shift
            continue
        fi
        case "$opt" in
          -y|--yes|-h|--help|--dry-run|--emulators|--no-clipboard|--no-sound|--no-3d|--no-signature-check)
            [ "$has_val" = false ] || die "$opt takes no value — see $(setup_cmd) --help."
            case "$opt" in
              -y|--yes)       ASSUME_YES=true ;;
              -h|--help)      SHOW_HELP=true ;;
              --dry-run)      DRY_RUN=true ;;
              --emulators)    VERIFY_EMULATORS=true ;;
              --no-clipboard) CLIPBOARD=false; CREATE_OPTION="${CREATE_OPTION:-$opt}" ;;
              --no-sound)     SOUND=false; CREATE_OPTION="${CREATE_OPTION:-$opt}" ;;
              --no-3d)        GPU_ACCEL=false; CREATE_OPTION="${CREATE_OPTION:-$opt}" ;;
              --no-signature-check) SIGNATURE_CHECK=false; CREATE_OPTION="${CREATE_OPTION:-$opt}" ;;
            esac
            ;;
          -n|--name|-c|--cpus|-m|--memory|-d|--disk|--network|--bridge|--dns|--allow|--block|--config|--storage|--remove|--verify)
            if [ "$has_val" = false ]; then
                [ $# -ge 2 ] || die "$opt needs a value — see $(setup_cmd) --help."
                case "$2" in -*) die "$opt needs a value, not the option '$2' — see $(setup_cmd) --help." ;; esac
                val="$2"
                shift
            fi
            [ -n "$val" ] || die "$opt needs a value — see $(setup_cmd) --help."
            case "$opt" in
              --remove|--verify) ;;
              *) CREATE_OPTION="${CREATE_OPTION:-$opt}" ;;
            esac
            case "$opt" in
              -n|--name)   OPT_NAME="$val"; NAME_WHERE="" ;;
              -c|--cpus)   OPT_CPUS="$val";   CPUS_SHOWN="$opt $val" ;;
              -m|--memory) OPT_MEMORY="$val"; MEMORY_SHOWN="$opt $val" ;;
              -d|--disk)   OPT_DISK="$val";   DISK_SHOWN="$opt $val" ;;
              --network)   set_network "$val" "$opt" ;;
              --bridge)    OPT_BRIDGE="$val"; BRIDGE_SHOWN="$opt $val" ;;
              --dns)       set_dns "$val" "$opt $val" ;;
              --allow)     ALLOW_RULES+=("$val"); ALLOW_SHOWN+=("--allow $val") ;;
              --block)     BLOCK_RULES+=("$val"); BLOCK_SHOWN+=("--block $val") ;;
              --config)    OPT_CONFIG="$(expand_home "$val")" ;;
              --storage)   OPT_STORAGE="$(expand_home "$val")"; STORAGE_SHOWN="$opt $val" ;;
              --remove)    REMOVE_NAME="$val" ;;
              --verify)    VERIFY_NAME="$val" ;;
            esac
            ;;
          -*) die "Unknown option '$1' — see $(setup_cmd) --help." ;;
          *)  die "Unexpected argument '$1': options start with - (to name the VM: -n $1) — see $(setup_cmd) --help." ;;
        esac
        shift
    done
}

# unquote VALUE: VALUE without one pair of surrounding "double" or 'single' quotes
unquote() {
    local v="$1"
    case "$v" in
      \"*\"|\'*\') [ ${#v} -ge 2 ] && v="${v:1:${#v}-2}" ;;
    esac
    printf '%s' "$v"
}

# known_setting KEY: whether KEY is a setting of the config file
known_setting() {
    case "$1" in
      ""|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZ_]*) return 1 ;;
      NAME|CPUS|MEMORY|DISK|NETWORK|BRIDGE|CLIPBOARD|SOUND|GPU_ACCEL|DNS|ALLOW|BLOCK|STORAGE) return 0 ;;
    esac
    case " ${TOOL_SETS[*]} " in *" $1 "*) return 0 ;; esac
    return 1
}

# read_config FILE: KEY=VALUE settings (see vm.conf.example). The file is read, never run: only
# the settings below are accepted, "#" starts a comment, and an empty value means the default.
read_config() {
    local file="$1" line key value shown n=0
    [ -f "$file" ] || die "Config file '$file' not found."
    [ -r "$file" ] || die "Can't read config file '$file'."
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        line="$(trim "${line%%#*}")"
        [ -n "$line" ] || continue
        case "$line" in
          *=*) ;;
          *) die "$file line $n: expected KEY=VALUE, got '$line'." ;;
        esac
        key="$(trim "${line%%=*}")"
        value="$(unquote "$(trim "${line#*=}")")"
        shown="$key=$value (in $file line $n)"
        # Checked before an empty value is skipped, so a misspelled setting never goes unnoticed
        known_setting "$key" \
            || die "$file line $n: unknown setting '$key'. The settings are listed in $REPO_DIR/vm.conf.example."
        [ -n "$value" ] || continue
        case "$key" in
          NAME)      OPT_NAME="$value"; NAME_WHERE="NAME in $file line $n" ;;
          CPUS)      OPT_CPUS="$value"; CPUS_SHOWN="$shown" ;;
          MEMORY)    OPT_MEMORY="$value"; MEMORY_SHOWN="$shown" ;;
          DISK)      OPT_DISK="$value"; DISK_SHOWN="$shown" ;;
          NETWORK)   set_network "$value" "NETWORK in $file line $n" ;;
          BRIDGE)    OPT_BRIDGE="$value"; BRIDGE_SHOWN="$shown" ;;
          CLIPBOARD) check_bool "$value" "CLIPBOARD in $file line $n"; CLIPBOARD="$(lowercase "$value")" ;;
          SOUND)     check_bool "$value" "SOUND in $file line $n"; SOUND="$(lowercase "$value")" ;;
          GPU_ACCEL) check_bool "$value" "GPU_ACCEL in $file line $n"; GPU_ACCEL="$(lowercase "$value")" ;;
          DNS)       set_dns "$value" "DNS in $file line $n" ;;
          ALLOW)     ALLOW_RULES+=("$value"); ALLOW_SHOWN+=("ALLOW=$value ($file line $n)") ;;
          BLOCK)     BLOCK_RULES+=("$value"); BLOCK_SHOWN+=("BLOCK=$value ($file line $n)") ;;
          STORAGE)   OPT_STORAGE="$(expand_home "$value")"; STORAGE_SHOWN="$shown" ;;
          *)
            # A tool set (known_setting allowed nothing else)
            check_bool "$value" "$key in $file line $n"
            printf -v "$key" '%s' "$(lowercase "$value")"
            ;;
        esac
    done < "$file"
}

# The command line overrides the config file wherever --config appears in it, so the options are
# read once to find --config, and again over the file's settings. --allow and --block rules add to
# its ALLOW and BLOCK lines.
parse_command_line() {
    local config
    set_defaults
    parse_args "$@"
    config="$OPT_CONFIG"
    if [ -n "$config" ]; then
        set_defaults
        read_config "$config"
        parse_args "$@"
    fi
}

# Options that can't work together, or not on this host. Needs HOST_KIND (backend_init).
check_option_combinations() {
    if [ -n "$VERIFY_NAME" ] && { [ -n "$REMOVE_NAME" ] || [ -n "$CREATE_OPTION" ] || [ "$DRY_RUN" = true ]; }; then
        die "--verify NAME works on its own (or with --emulators)."
    fi
    if [ "$VERIFY_EMULATORS" = true ] && [ -z "$VERIFY_NAME" ]; then
        die "--emulators is for --verify NAME: it boots sb-agent's Android emulators during the check."
    fi
    if [ -n "$REMOVE_NAME" ] && [ -n "$CREATE_OPTION" ]; then
        die "--remove NAME works on its own (or with --dry-run); $CREATE_OPTION is for creating a VM."
    fi
    if [ -n "$OPT_BRIDGE" ] && [ "$NETWORK_MODE" != bridged ]; then
        die "$BRIDGE_SHOWN only applies with --network bridged (NETWORK=bridged in a config file)."
    fi
    if [ -n "$OPT_STORAGE" ]; then
        [ "$HOST_KIND" = linux ] \
            || die "$STORAGE_SHOWN is for Linux hosts; UTM keeps its VMs in its own folder, ~/Library/Containers/com.utmapp.UTM/Data/Documents."
        case "$OPT_STORAGE" in
          /*) ;;
          *) die "$STORAGE_SHOWN needs a full path starting with /, e.g. /mnt/vms/xubuntu26-sb2." ;;
        esac
    fi
}

# =============================================================================================
# Tool sets (TOOL_SET_TABLE, in host/common.sh)
# =============================================================================================

tool_option() { printf -- '--%s' "$(lowercase "$1")"; }

# tool_options: every tool set's option, separated by spaces
tool_options() {
    local tool list=""
    for tool in "${TOOL_SETS[@]}"; do
        list="${list:+$list }$(tool_option "$tool")"
    done
    printf '%s\n' "$list"
}

# option_tool OPTION: the tool set that OPTION turns on (GROK for --grok) on stdout; fails if none
option_tool() {
    local name tool
    case "$1" in --*) ;; *) return 1 ;; esac
    name="$(printf '%s' "${1#--}" | tr '[:lower:]' '[:upper:]')"
    for tool in "${TOOL_SETS[@]}"; do
        if [ "$tool" = "$name" ] && [ "$1" = "$(tool_option "$tool")" ]; then
            printf '%s\n' "$tool"
            return 0
        fi
    done
    return 1
}

# tool_field TOOL N: field N of TOOL's line in TOOL_SET_TABLE on stdout (1 AT LOGIN, 2 APP); fails
# if TOOL has no line there, or the field is empty
tool_field() {
    local row fields
    for row in "${TOOL_SET_TABLE[@]}"; do
        [ "${row%%|*}" = "$1" ] || continue
        IFS='|' read -r -a fields <<< "$row"
        [ -n "${fields[$2]:-}" ] || return 1
        printf '%s\n' "${fields[$2]}"
        return 0
    done
    return 1
}

# user_tool_title TOOL: what sb-agent's first desktop login installs for TOOL, in its home, on
# stdout; fails for the tool sets that are only system apps
user_tool_title() { tool_field "$1" 1; }

# app_tool_title TOOL: the system app the VM's install puts in for TOOL, for sb-agent only, on
# stdout; fails if there's none
app_tool_title() { tool_field "$1" 2; }

# tool_title TOOL: what the setup summary calls TOOL: both of the above, joined by " + "
tool_title() {
    local login app
    login="$(user_tool_title "$1")" || login=""
    app="$(app_tool_title "$1")" || app=""
    if [ -n "$login" ] && [ -n "$app" ]; then
        echo "$login + $app"
    else
        echo "${login:-${app:-$1}}"
    fi
}

# tool_help: usage()'s lines for the tool sets: each option, and what it installs
tool_help() {
    local row fields i
    for row in "${TOOL_SET_TABLE[@]}"; do
        IFS='|' read -r -a fields <<< "$row"
        printf '  %-11s  %s\n' "$(tool_option "${fields[0]}")" "${fields[3]}"
        for ((i = 4; i < ${#fields[@]}; i++)); do
            printf '%15s%s\n' "" "${fields[$i]}"
        done
    done
}

# no_arm64_build TOOL: why TOOL can't be installed on an Apple silicon (ARM) guest, on stdout;
# fails if it can. Every other tool set has an official arm64 Linux build.
no_arm64_build() {
    case "$1" in
      ANDROID)
        echo "Google ships no Android Studio, emulator, platform-tools (adb), build-tools or aapt2 for ARM64 Linux" \
            "(\"Linux machines with ARM-based CPUs aren't currently supported\"), and UTM gives the VM no nested virtualization for an emulator." \
            "Develop for Android on macOS itself, or make the Android sandbox on a Linux or Intel Mac host."
        ;;
      *) return 1 ;;
    esac
}

check_tools() {
    local tool why problems=()
    TOOLS_CHOSEN=()
    for tool in "${TOOL_SETS[@]}"; do
        [ "${!tool}" = true ] || continue
        TOOLS_CHOSEN+=("$tool")
        if [ "$GUEST_ARCH" = aarch64 ] && why="$(no_arm64_build "$tool")"; then
            problems+=("$(tool_option "$tool") isn't available on an Apple silicon (ARM) VM: $why")
        fi
    done
    [ ${#problems[@]} -eq 0 ] || die_list "Can't install every tool set you chose:" "${problems[@]}"
    ANDROID_CAVEAT=""
    if [ "$ANDROID" = true ] && [ "$HOST_KIND" = mac ]; then
        ANDROID_CAVEAT="On an Intel Mac, Android Studio, the SDK, Gradle builds and adb work in the VM, but the emulator can't run there: UTM can't give the VM hardware virtualization. Run your apps on the Mac instead, with its own adb, once you've fetched, scanned and reviewed the code (docs/android.md)."
    fi
}
