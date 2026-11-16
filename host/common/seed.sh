# shellcheck shell=bash
# What goes into the VM's seed: SSH keys, the time zone, the settings, and rendering it.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# SSH_PUBKEYS: every ~/.ssh/id_*.pub, plus the sandbox key if there is one. They're installed in
# both accounts; password logins over SSH are off in the VM. SSH certificates (id_*-cert.pub)
# aren't keys for authorized_keys, so they're left out, and so is (with a warning, counted in
# SSH_KEYS_SKIPPED) a file that can't be read, isn't an OpenSSH public key, or holds only DSA keys
# (a DSA line next to other keys is left out with a warning). A private key saved as .pub stops
# setup.sh.
find_ssh_keys() {
    local f rc key_note
    SSH_PUBKEYS=(); SSH_KEYS_SKIPPED=0
    for f in "$HOME"/.ssh/id_*.pub "$SANDBOX_KEY.pub"; do
        [ -e "$f" ] || continue
        case "$f" in *-cert.pub|*$'\n'*) continue ;; esac
        rc=0
        python3 -I "$REPO_DIR/host/common/render-seed.py" --check-key "$f" 2>/dev/null || rc=$?
        case "$rc" in
          0) SSH_PUBKEYS+=("$f") ;;
          3) die "$(tilde "$f") holds a private key, not a public one. setup.sh never copies private keys into a VM; rename that file so it doesn't end in .pub (and keep it private: chmod 600), then run setup.sh again." ;;
          5) WARNINGS+=("Can't read $(tilde "$f"), so it isn't installed in the VM for SSH.") ;;
          6) WARNINGS+=("$(tilde "$f") has no key in it, so it's skipped.") ;;
          7) key_note="$(tilde "$f") is an RFC 4716 (SSH2, e.g. PuTTYgen's) public key, which the VM can't use as it is, so it isn't installed in the VM for SSH."
             key_note="$key_note To use it, convert it to OpenSSH's format with the command below, then move the original out of ~/.ssh (setup.sh reads every id_*.pub there):"
             WARNINGS+=("$key_note ssh-keygen -i -f $(shown_path "$f") > $(shown_path "${f%.pub}-openssh.pub")") ;;
          8) WARNINGS+=("$(tilde "$f") is a DSA key, which the VM's OpenSSH can't use (OpenSSH 10.0 removed DSA), so it isn't installed in the VM for SSH. Make a newer key with: ssh-keygen -t ed25519") ;;
          9) SSH_PUBKEYS+=("$f"); rc=0
             WARNINGS+=("$(tilde "$f") also holds a DSA key, which the VM's OpenSSH can't use (OpenSSH 10.0 removed DSA), so only its other keys are installed in the VM for SSH.") ;;
          *) WARNINGS+=("$(tilde "$f") isn't an OpenSSH public key (one line per key, like: ssh-ed25519 AAAA... comment), so it isn't installed in the VM for SSH.") ;;
        esac
        [ "$rc" -eq 0 ] || SSH_KEYS_SKIPPED=$((SSH_KEYS_SKIPPED + 1))
    done
    SSH_KEY_NEEDED=false
    [ ${#SSH_PUBKEYS[@]} -gt 0 ] || SSH_KEY_NEEDED=true
}

# check_ssh_keygen: stops unless ssh-keygen is there, when the VM needs a new key (SSH_KEY_NEEDED).
# A dry run makes this check too, without making the key.
check_ssh_keygen() {
    [ "$SSH_KEY_NEEDED" = true ] || return 0
    command -v ssh-keygen >/dev/null 2>&1 \
        || die "ssh-keygen not found, and the VM needs an SSH key from this host. Install OpenSSH's client tools, or put a key in ~/.ssh (ssh-keygen -t ed25519), then run setup.sh again."
}

# Real runs only, after confirmation: create the sandbox key if the host has none
ensure_ssh_key() {
    [ "$SSH_KEY_NEEDED" = true ] || return 0
    check_ssh_keygen
    [ -d "$HOME/.ssh" ] || mkdir -m 700 "$HOME/.ssh" || die "Couldn't create $HOME/.ssh."
    if [ -f "$SANDBOX_KEY" ]; then
        # The key is there but its .pub was deleted: derive it rather than overwrite the key
        info "Recreating $SANDBOX_KEY.pub from $SANDBOX_KEY..."
        ssh-keygen -y -f "$SANDBOX_KEY" > "$SANDBOX_KEY.pub" || die "Couldn't read $SANDBOX_KEY."
    else
        info "Creating an SSH key for the VM: $SANDBOX_KEY (no passphrase)..."
        ssh-keygen -q -t ed25519 -N '' -C sandbox-vm -f "$SANDBOX_KEY" || die "Couldn't create $SANDBOX_KEY."
    fi
    SSH_PUBKEYS=("$SANDBOX_KEY.pub")
    SSH_KEY_NEEDED=false
}

# detect_timezone LOCALTIME TIMEZONE_FILE (/etc/localtime /etc/timezone; tests pass others): sets
# TIMEZONE and TIMEZONE_NOTE, this host's time zone for the VM, by a name the VM's tzdata has (see
# host/common/timezone.py)
detect_timezone() {
    local out zone how host
    out="$(python3 -I "$REPO_DIR/host/common/timezone.py" "$1" "$2" 2>/dev/null)" || out=""
    IFS=$'\t' read -r zone how host <<EOF
$out
EOF
    # What render-seed.py accepts, with the characters listed out (see ALNUM)
    if [[ ! "$zone" =~ ^[${ALNUM}_+-]+(/[${ALNUM}_+-]+)*$ ]]; then
        zone=Etc/UTC; how=unknown; host=""
    fi
    case "$how" in
      same)    TIMEZONE_NOTE="this host's" ;;
      renamed) TIMEZONE_NOTE="this host's $host, by its current name" ;;
      matched) TIMEZONE_NOTE="the same rules as this host's zone, whose name it couldn't read" ;;
      *)
        if [ -n "$host" ]; then
            TIMEZONE_NOTE="this host's zone $host isn't one Ubuntu's tzdata has"
        else
            TIMEZONE_NOTE="couldn't read this host's"
        fi
        TIMEZONE_NOTE="$TIMEZONE_NOTE; change it in the VM with: sudo timedatectl set-timezone Area/City"
        ;;
    esac
    TIMEZONE="$zone"
}

# =============================================================================================
# Seed
# =============================================================================================

# setting KEY VALUE: one line of render-seed.py's settings file (values are single lines)
setting() {
    case "$2" in
      *$'\n'*) die "The seed setting $1 has a line break in it: '$2'." ;;
    esac
    printf '%s=%s\n' "$1" "$2"
}

write_seed_settings() {
    local tool f line
    {
        setting VM_NAME "$VM_NAME"
        setting HOSTNAME "$VM_HOSTNAME"
        # New for every VM, so cloud-init in the installer never takes it for an earlier one
        setting INSTANCE_ID "$VM_HOSTNAME-$(date -u +%Y%m%dT%H%M%SZ)"
        setting GUEST_ARCH "$GUEST_ARCH"
        setting HOST_PLATFORM "$HOST_KIND"
        setting UBUNTU_RELEASE "$UBUNTU_RELEASE"
        setting SOURCE_ID "$SOURCE_ID"
        setting SWITCH_TO_XUBUNTU "$SWITCH_TO_XUBUNTU"
        setting TIMEZONE "$TIMEZONE"
        setting CPUS "$VM_CPUS"
        setting MEMORY_MIB "$VM_RAM_MIB"
        setting DISK_GIB "$VM_DISK_GIB"
        setting NETWORK_MODE "$NETWORK_MODE"
        setting CLIPBOARD "$CLIPBOARD"
        setting SOUND "$SOUND"
        setting GPU_ACCEL "$GPU_ACCEL"
        setting DNS "$DNS_SERVERS"
        # The tool sets' names, then each one's value
        setting TOOL_SETS "${TOOL_SETS[*]}"
        for tool in "${TOOL_SETS[@]}"; do
            setting "$tool" "${!tool}"
        done
        for f in ${SSH_PUBKEYS[@]+"${SSH_PUBKEYS[@]}"}; do
            setting SSH_PUBKEY "$f"
        done
        for line in ${FW_RULES[@]+"${FW_RULES[@]}"}; do
            setting FW_RULE "$line"
        done
        for line in ${FW_DETECTED[@]+"${FW_DETECTED[@]}"}; do
            setting FW_DETECTED "$line"
        done
    } > "$1"
}

# Catches YAML mistakes here rather than 10 minutes into the install, where PyYAML isn't there to
# do it (render-seed.py checks with PyYAML when it can import it; macOS doesn't ship it, but
# ships ruby).
check_user_data_yaml() {
    local user_data="$1"
    if python3 -I -c 'import yaml' 2>/dev/null; then
        return 0
    fi
    if command -v ruby >/dev/null 2>&1; then
        # The same checks as render-seed.py's PyYAML ones (macOS's ruby is 2.6: nothing newer). The
        # installer runs each late-command as sh -c STRING, or a list of strings as a command line;
        # one argument may be at most 131071 bytes.
        ruby -ryaml -e '
            y = YAML.safe_load(File.read(ARGV[0], encoding: "UTF-8"))
            a = (y.is_a?(Hash) && y["autoinstall"]) or abort "no autoinstall key"
            late = a.is_a?(Hash) && a["late-commands"]
            (late.is_a?(Array) && !late.empty?) or abort "no autoinstall late-commands list"
            late.each_with_index do |c, i|
              n = i + 1
              if c.is_a?(Array)
                c.all? { |arg| arg.is_a?(String) } or abort "late-command #{n} is a list with something other than strings in it: #{c.inspect}"
              elsif !c.is_a?(String)
                abort "late-command #{n} is a YAML #{c.class}, not a command: #{c.inspect}. Quote it, or write it as a | block (in a plain YAML string, a colon and a space start a mapping)"
              elsif c.bytesize > 131071
                abort "late-command #{n} is #{c.bytesize} bytes; the installer runs it as sh -c COMMAND, which allows at most 131071: split it, or move it into a script in vm/"
              end
            end
        ' "$user_data" || die "The rendered user-data doesn't work as the installer's autoinstall config (see above)."
        ok "user-data checked: valid YAML with an autoinstall section and late-commands (ruby)."
    else
        warn "Neither PyYAML nor ruby is installed, so the rendered user-data's YAML wasn't checked."
    fi
}

# render_seed: renders the seed (user-data, meta-data, vendor-data, sb/) into a new temporary
# folder, SEED_STAGE, checks it, and removes it again when setup.sh exits
render_seed() {
    local settings
    make_temp_dir
    settings="$TEMP_DIR/settings"
    SEED_STAGE="$TEMP_DIR/seed"
    write_seed_settings "$settings"
    info "Rendering the seed from $REPO_DIR/vm..."
    python3 -I "$REPO_DIR/host/common/render-seed.py" "$REPO_DIR/vm" "$settings" "$SEED_STAGE" \
        || die "Couldn't render the seed (see above)."
    check_user_data_yaml "$SEED_STAGE/user-data"
}
