# shellcheck shell=bash
# The Ubuntu release and its installer ISO: picking the release, checking SHA256SUMS and
# its signature, downloading the ISO.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# Where this guest architecture's installer comes from. Xubuntu publishes no arm64 ISO, so an
# aarch64 guest installs from the Ubuntu Desktop arm64 ISO and switches to Xubuntu during the
# install (the SWITCH_TO_XUBUNTU blocks in vm/user-data). Once a Xubuntu arm64 ISO exists, point
# the aarch64 case at it like the x86_64 one and set SWITCH_TO_XUBUNTU=false.
release_source() {
    case "$GUEST_ARCH" in
      x86_64)
        RELEASES_URL="$CDIMAGE/xubuntu/releases"; ISO_PREFIX=xubuntu; ISO_ARCH=amd64
        SWITCH_TO_XUBUNTU=false; SOURCE_ID=xubuntu-desktop
        ;;
      aarch64)
        RELEASES_URL="$CDIMAGE/ubuntu/releases"; ISO_PREFIX=ubuntu; ISO_ARCH=arm64
        SWITCH_TO_XUBUNTU=true; SOURCE_ID=ubuntu-desktop-minimal
        ;;
      *) die "The backend set GUEST_ARCH='$GUEST_ARCH'; setup.sh builds x86_64 or aarch64 guests." ;;
    esac
}

# iso_name VERSION: the installer ISO's file name for VERSION
iso_name() { printf '%s-%s-desktop-%s.iso' "$ISO_PREFIX" "$1" "$ISO_ARCH"; }

# release_sha256 VERSION: the ISO's SHA-256 from VERSION's SHA256SUMS on stdout. Fails with 1 if
# SHA256SUMS can't be read (no answer, a timeout, a server error), 2 if it doesn't list the ISO, 3
# if cdimage says it isn't there (404 or 410): VERSION isn't released, or not yet: cdimage lists a
# new LTS's folder months before its release day, with only snapshots and a beta in it.
release_sha256() {
    local sums rc=0 code="" hash nl=$'\n'
    # -w adds the HTTP status on a last line of its own, also when -f fails the transfer (000 when
    # no server answered). A curl that didn't print it gets 1, as for any other failure.
    sums="$(curl -fsSL --max-time 30 -w '\n%{http_code}' "$RELEASES_URL/$1/release/SHA256SUMS" 2>/dev/null)" || rc=$?
    case "$sums" in
      *"$nl"[0-9][0-9][0-9]) code="${sums##*"$nl"}"; sums="${sums%"$nl"*}" ;;
    esac
    if [ "$rc" -ne 0 ]; then
        case "$code" in 404|410) return 3 ;; esac
        return 1
    fi
    # Lines are "<hash> *<file name>"; compare the name exactly (a regex would let "." match anything)
    hash="$(awk -v f="*$(iso_name "$1")" '$2 == f {print $1; exit}' <<< "$sums")"
    [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || return 2
    echo "$hash"
}

# The newest LTS release cdimage lists for this arch: the highest even-year .04 (or .04.N point
# release) version whose SHA256SUMS includes the ISO. Sets LATEST_VERSION and LATEST_SHA256. Only
# the directory index and those checksum files are fetched; the ISO itself waits for fetch_iso.
# A release whose SHA256SUMS doesn't list the ISO (not built for this arch, or a directory cdimage
# keeps without its ISOs) or isn't there at all (a coming release, with only snapshots and a beta)
# is skipped; one whose SHA256SUMS can't be read stops the search, rather than quietly building an
# older release after a network hiccup.
# Returns 0 found; 1 the index can't be read or lists no LTS release; 2 none lists the ISO; 3
# LATEST_VERSION's SHA256SUMS can't be read.
latest_release() {
    local versions v hash rc
    LATEST_VERSION=""; LATEST_SHA256=""
    versions="$(curl -fsSL --max-time 30 "$RELEASES_URL/" 2>/dev/null \
        | grep -oE 'href="[0-9][02468]\.04(\.[0-9]+)?/"' \
        | sed -E 's#^href="##; s#/"$##' | sort -uVr)" || return 1
    [ -n "$versions" ] || return 1
    while read -r v; do
        [ -n "$v" ] || continue
        rc=0
        hash="$(release_sha256 "$v")" || rc=$?
        case "$rc" in
          0) LATEST_VERSION="$v"; LATEST_SHA256="$hash"; return 0 ;;
          2|3) continue ;;
          *) LATEST_VERSION="$v"; return 3 ;;
        esac
    done <<EOF
$versions
EOF
    return 2
}

# The newest LTS's two-digit year as of today, for --help when cdimage can't be reached: LTS
# releases come out in April of even years.
guess_lts_yy() {
    local yy month
    yy=$(( 10#$(date +%y) )); month=$(( 10#$(date +%m) ))
    if (( yy % 2 == 1 )); then
        yy=$(( yy - 1 ))
    elif (( month < 5 )); then
        yy=$(( yy - 2 ))
    fi
    printf '%02d' "$yy"
}

# resolve_release [tolerant]: UBUNTU_RELEASE (latest, or a pinned LTS version) → the release, its
# ISO's name, URL and checksum. Only LTS releases (even-year .04 and their point releases) are
# built: they're the ones with five years of security updates. "tolerant" (for --help) sets
# UBUNTU_RELEASE=unknown instead of stopping when cdimage can't be reached.
resolve_release() {
    local tolerant="${1:-}" rc
    release_source
    UBUNTU_RELEASE="${UBUNTU_RELEASE:-latest}"
    ISO_SHA256=""
    if [ "$UBUNTU_RELEASE" = latest ]; then
        rc=0
        latest_release || rc=$?
        if [ "$rc" -eq 0 ]; then
            UBUNTU_RELEASE="$LATEST_VERSION"
            ISO_SHA256="$LATEST_SHA256"
        elif [ -n "$tolerant" ]; then
            UBUNTU_RELEASE=unknown
        else
            case "$rc" in
              3) die "Couldn't read $RELEASES_URL/$LATEST_VERSION/release/SHA256SUMS, the checksums of the newest LTS release ($LATEST_VERSION) — is cdimage.ubuntu.com reachable?" \
                    "setup.sh doesn't fall back to an older release on its own: run it again once cdimage answers," \
                    "or build an older LTS release on purpose with UBUNTU_RELEASE=VERSION $(setup_cmd)." ;;
              2) die "No LTS release at $RELEASES_URL lists $(iso_name "<version>") in its SHA256SUMS. To build a specific LTS release, set UBUNTU_RELEASE (e.g. UBUNTU_RELEASE=26.04.1 $(setup_cmd))." ;;
              *) die "Couldn't find the newest LTS release at $RELEASES_URL — is cdimage.ubuntu.com reachable? To build a specific LTS release, set UBUNTU_RELEASE (e.g. UBUNTU_RELEASE=26.04.1 $(setup_cmd))." ;;
            esac
        fi
    elif [[ ! "$UBUNTU_RELEASE" =~ ^[0123456789][02468]\.04(\.[0123456789]+)?$ ]]; then
        die "UBUNTU_RELEASE '$UBUNTU_RELEASE' isn't an LTS release. Use latest, or an LTS version such as 26.04.1."
    else
        rc=0
        ISO_SHA256="$(release_sha256 "$UBUNTU_RELEASE")" || rc=$?
        if [ "$rc" -ne 0 ] && [ -z "$tolerant" ]; then
            case "$rc" in
              2) die "$(iso_name "$UBUNTU_RELEASE") isn't listed in $RELEASES_URL/$UBUNTU_RELEASE/release/SHA256SUMS: cdimage keeps the ISOs of only the latest point releases. Use UBUNTU_RELEASE=latest (the default), or a point release that file lists." ;;
              3) die "cdimage has no $RELEASES_URL/$UBUNTU_RELEASE/release/SHA256SUMS: $UBUNTU_RELEASE isn't released (or not yet: before its release day cdimage has only snapshots and a beta of it). Use UBUNTU_RELEASE=latest (the default), or a released LTS version." ;;
              *) die "Couldn't read $RELEASES_URL/$UBUNTU_RELEASE/release/SHA256SUMS — is cdimage.ubuntu.com reachable, and is $UBUNTU_RELEASE a published release?" ;;
            esac
        fi
    fi
    if [ "$UBUNTU_RELEASE" = unknown ]; then
        RELEASE_YY="$(guess_lts_yy)"
        ISO_FILENAME="$(iso_name "<newest LTS>")"
        ISO_URL_BASE="$RELEASES_URL"
    else
        RELEASE_YY="${UBUNTU_RELEASE%%.*}"
        ISO_FILENAME="$(iso_name "$UBUNTU_RELEASE")"
        ISO_URL_BASE="$RELEASES_URL/$UBUNTU_RELEASE/release"
    fi
    ISO_URL="$ISO_URL_BASE/$ISO_FILENAME"
}

# Real and dry runs: tell the maintainer when the Ubuntu-then-switch install is no longer needed
check_xubuntu_arm64_iso() {
    [ "$SWITCH_TO_XUBUNTU" = true ] || return 0
    if curl -fsIo /dev/null --max-time 15 \
        "$CDIMAGE/xubuntu/releases/$UBUNTU_RELEASE/release/xubuntu-$UBUNTU_RELEASE-desktop-arm64.iso"; then
        warn "Xubuntu now publishes an arm64 ISO — see docs/maintaining.md, \"When Xubuntu ships an arm64 ISO\"."
    fi
}

# iso_run COMMAND...: a command that changes the ISO cache, with sudo where the backend says so
# (ISO_SUDO: empty on a Mac, sudo on Linux, whose cache is root-owned)
iso_run() {
    if [ -n "${ISO_SUDO:-}" ]; then
        "$ISO_SUDO" "$@"
    else
        "$@"
    fi
}

iso_matches() { [ "$(sha256_file "$1")" = "$ISO_SHA256" ]; }

# Adds a problem when gpgv is missing, so setup.sh stops before it changes anything
check_signature_tool() {
    [ "$SIGNATURE_CHECK" = true ] || return 0
    command -v gpgv >/dev/null 2>&1 ||
        PROBLEMS+=("gpgv is missing, and setup.sh needs it to check Ubuntu's signature on the ISO's checksums. On a Mac: brew install gnupg (https://brew.sh). On Linux: sudo apt install gpgv. Or, to rely on HTTPS alone: --no-signature-check.")
}

# verify_release_sums: checks that the release's SHA256SUMS is signed by Ubuntu's CD image key and
# lists ISO_SHA256, so the ISO's checksum rests on Ubuntu's signature, not on HTTPS alone. gpgv
# checks it offline with the repo's copy of the key (CDIMAGE_KEY_FILE), and only a signature by
# CDIMAGE_SIGNER_FPR counts. Stops on a bad signature, a mismatch, or anything else that keeps the
# signature from being checked. Only --no-signature-check skips it, with a warning.
verify_release_sums() {
    local dir status="" hash
    if [ "$SIGNATURE_CHECK" = false ]; then
        warn "--no-signature-check: Ubuntu's signature on SHA256SUMS wasn't checked, so the ISO's checksum rests on HTTPS alone."
        return 0
    fi
    make_temp_dir
    dir="$TEMP_DIR/sums"
    mkdir -p "$dir/gnupg" && chmod 700 "$dir/gnupg"
    { curl -fsSL --max-time 30 -o "$dir/SHA256SUMS" "$ISO_URL_BASE/SHA256SUMS" &&
        curl -fsSL --max-time 30 -o "$dir/SHA256SUMS.gpg" "$ISO_URL_BASE/SHA256SUMS.gpg"; } 2>/dev/null ||
        die "Couldn't download $ISO_URL_BASE/SHA256SUMS and its signature, SHA256SUMS.gpg — is cdimage.ubuntu.com reachable?"
    status="$(GNUPGHOME="$dir/gnupg" gpgv --status-fd 1 --keyring "$CDIMAGE_KEY_FILE" \
        "$dir/SHA256SUMS.gpg" "$dir/SHA256SUMS" 2>/dev/null)" || true
    case "$status" in
      *"[GNUPG:] VALIDSIG $CDIMAGE_SIGNER_FPR "*) ;;
      *) die "$ISO_URL_BASE/SHA256SUMS isn't signed by Ubuntu's CD image key ($CDIMAGE_SIGNER_FPR), so the ISO can't be trusted. Run setup.sh again later; if it happens again, see https://ubuntu.com/tutorials/how-to-verify-ubuntu." ;;
    esac
    hash="$(awk -v f="*$ISO_FILENAME" '$2 == f {print $1; exit}' "$dir/SHA256SUMS")"
    [ "$hash" = "$ISO_SHA256" ] ||
        die "The signed SHA256SUMS lists a different checksum for $ISO_FILENAME than setup.sh read moments ago. Run setup.sh again."
    ok "SHA256SUMS is signed by Ubuntu's CD image key."
}

# fetch_iso CACHE_DIR: makes sure CACHE_DIR/ISO_FILENAME exists and matches the release's SHA256SUMS,
# and sets ISO_PATH to it. The ISO is downloaded into a .part file of this run's own, so an
# interrupted download is never taken for the ISO, and two runs at once don't touch each other's
# download. It's checked before it's kept.
fetch_iso() {
    local cache="$1" iso part dir
    [ "$DRY_RUN" = false ] || die "fetch_iso was called in a dry run, which must not download or change anything (a bug in the backend)."
    [ -n "${ISO_SHA256:-}" ] || die "fetch_iso: the ISO's checksum isn't known (resolve_release didn't run)."
    iso="$cache/$ISO_FILENAME"
    # For the backend, which attaches this file to the VM
    # shellcheck disable=SC2034
    ISO_PATH="$iso"
    if [ ! -d "$cache" ]; then
        info "Creating the ISO cache folder $cache..."
        iso_run mkdir -p "$cache" || die "Couldn't create $cache."
        iso_run chmod 755 "$cache"
    fi

    if [ -f "$iso" ] && [ ! -r "$iso" ]; then
        warn "Can't read the cached $iso to check it; downloading it again."
        iso_run rm -f "$iso"
    fi
    if [ -f "$iso" ]; then
        info "Checking the cached $ISO_FILENAME against SHA256SUMS..."
        if iso_matches "$iso"; then
            ok "Cached ISO verified: $iso"
            return 0
        fi
        warn "The cached $iso doesn't match SHA256SUMS (a damaged copy, or the ISO was rebuilt); downloading it again."
        iso_run rm -f "$iso"
    fi

    # curl runs as you, so it keeps your proxy settings, which sudo would drop. With ISO_SUDO (the
    # cache is root's), it downloads into a folder of yours in the cache, which stays for the next
    # runs; on the same disk, the move into the cache is a rename.
    dir="$cache"
    if [ -n "${ISO_SUDO:-}" ]; then
        dir="$cache/.download-$(id -un)"
        [ -d "$dir" ] || iso_run install -d -m 700 -o "$(id -un)" "$dir" || die "Couldn't create $dir."
    fi
    # Left by a run that was killed while it downloaded: a download in progress writes to its file
    # all the time. (On Ctrl+C or an error, a run removes its own file.)
    find "$dir" -maxdepth 1 -type f -name '*.iso.part*' -mmin +60 -exec rm -f {} + 2>/dev/null || true
    part="$(mktemp "$dir/$ISO_FILENAME.part.XXXXXX")" || die "Couldn't create a file in $dir."
    CLEANUP_PATHS+=("$part")
    info "Downloading $ISO_FILENAME (about $ISO_ROOM_GIB GiB) from $ISO_URL_BASE..."
    if ! curl -fL --progress-bar -o "$part" "$ISO_URL"; then
        rm -f "$part"
        die "Download failed for $ISO_URL. Check this host's network connection and run setup.sh again."
    fi
    info "Verifying the SHA256 checksum..."
    if ! iso_matches "$part"; then
        rm -f "$part"
        die "The downloaded ISO doesn't match $ISO_URL_BASE/SHA256SUMS (a damaged download). Run setup.sh again."
    fi
    # Readable by all, whatever your umask, and on Linux root's, like the cache. The file is in a
    # folder of yours, so you can remove it even once it's root's.
    if ! { iso_run chmod 644 "$part" && { [ -z "${ISO_SUDO:-}" ] || iso_run chown root:root "$part"; } &&
            iso_run mv "$part" "$iso"; }; then
        rm -f "$part"
        die "Couldn't move the downloaded ISO into $cache."
    fi
    ok "ISO downloaded and verified: $iso"
}
