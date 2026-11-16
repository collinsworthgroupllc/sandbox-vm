# shellcheck shell=bash
# Output (info, ok, warn, die, row), small string and size helpers, cleanup traps and the
# temp folder.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# --- Output ---
if [ -t 1 ] && [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    RED=$'\033[0;31m'; GRN=$'\033[0;32m'; YLW=$'\033[1;33m'; CYN=$'\033[0;36m'; RST=$'\033[0m'
else
    RED=""; GRN=""; YLW=""; CYN=""; RST=""
fi
# Messages are printed as-is (%s), so a backslash in a value can't garble them.
info() { printf '%s[•]%s %s\n' "$CYN" "$RST" "$*"; }
important() { printf '%s[★] %s%s\n' "$YLW" "$*" "$RST"; }   # all bold yellow: not to be missed
# show_command COMMAND: COMMAND alone on its own line, after a blank line, so a triple-click in the
# terminal copies just the command
show_command() { echo; note "    $1"; }
ok()   { printf '%s[✓]%s %s\n' "$GRN" "$RST" "$*"; }
warn() { printf '%s[!]%s %s\n' "$YLW" "$RST" "$*"; }
note() { printf '    %s\n' "$*"; }
die()  { printf '%s[✗]%s %s\n' "$RED" "$RST" "$*" >&2; exit 1; }

# die_list HEADER ITEM...: die with HEADER and one bullet per ITEM
die_list() {
    local item
    printf '%s[✗]%s %s\n' "$RED" "$RST" "$1" >&2
    shift
    for item in "$@"; do
        printf '    • %s\n' "$item" >&2
    done
    exit 1
}

# row LABEL TEXT: one summary line, TEXT wrapped at 100 columns and indented under LABEL
row() {
    local label="$1" line
    while IFS= read -r line; do
        printf '  %-11s%s\n' "$label" "$line"
        label=""
    done <<EOF
$(printf '%s\n' "$2" | fold -s -w 87 | sed 's/ *$//')
EOF
}

# --- Small helpers ---
lowercase() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# tilde PATH: PATH with the home folder shown as ~ (a literal ~: the output is only ever shown)
# shellcheck disable=SC2088
tilde() {
    case "$1" in
      "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;;
      *) printf '%s' "$1" ;;
    esac
}

# How the user ran setup.sh (SETUP_CMD, set by main), for "run this" hints: quoted, so a path with a
# space pastes
setup_cmd() { shown_path "${SETUP_CMD:-./setup.sh}"; }
# setup.sh by its full path, for commands to paste into another terminal: the next steps
full_setup_cmd() { shown_path "$REPO_DIR/setup.sh"; }

# shell_quote WORD: WORD as it can be pasted into a shell command: as it is when it's plain, else
# in single quotes ('it'\''s')
shell_quote() {
    case "$1" in
      "" | *[!"$ALNUM"._/@%+=:,-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
      *) printf '%s' "$1" ;;
    esac
}

# shown_path PATH: PATH for a command the user may paste, with the home folder shown as ~
# (~/'My Projects/x' when it needs quoting: the ~/ stays outside the quotes, so it's expanded)
# shellcheck disable=SC2088
shown_path() {
    case "$1" in
      "$HOME"/*) printf '~/%s' "$(shell_quote "${1#"$HOME"/}")" ;;
      *) shell_quote "$1" ;;
    esac
}

# expand_home PATH: PATH with a leading ~ or ~/ as the home folder (as a shell would do it, for
# values it doesn't expand: a config file's, or --storage=~/x); ~user isn't expanded. (The ~ is
# quoted on purpose: it's matched, not expanded.)
# shellcheck disable=SC2088
expand_home() {
    case "$1" in
      "~") printf '%s' "$HOME" ;;
      "~/"*) printf '%s/%s' "${HOME%/}" "${1#"~/"}" ;;
      *) printf '%s' "$1" ;;
    esac
}

# trim TEXT: TEXT without leading and trailing white space (\r included, for files saved on Windows)
trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

min() { if [ "$1" -le "$2" ]; then echo "$1"; else echo "$2"; fi; }

# plural N WORD: "1 CPU", "2 CPUs"
plural() { if [ "$1" -eq 1 ]; then printf '%s %s' "$1" "$2"; else printf '%s %ss' "$1" "$2"; fi; }

# SIZE → MiB on stdout (bare number = GiB; M, G, T may be followed by B or iB; binary units);
# returns 1 if SIZE isn't a size.
size_to_mib() {
    local re="^0*([$DIGIT]{1,12})([MGT](I?B)?)?\$" v
    v="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
    [[ "$v" =~ $re ]] || return 1
    case "${BASH_REMATCH[2]:0:1}" in
      M)    echo $(( 10#${BASH_REMATCH[1]} )) ;;
      G|"") echo $(( 10#${BASH_REMATCH[1]} * 1024 )) ;;
      T)    echo $(( 10#${BASH_REMATCH[1]} * 1024 * 1024 )) ;;
    esac
}

# MiB → "18 GiB" (or "4608 MiB" if it isn't a whole number of GiB).
fmt_mib() {
    if (( $1 % 1024 == 0 )); then echo "$(( $1 / 1024 )) GiB"; else echo "$1 MiB"; fi
}

# MiB → GiB with one decimal, rounded down so a limit is never shown above what it really is:
# "61.6 GiB", or "18 GiB" when it's whole. Every size shown in GiB comes through here.
fmt_gib() {
    if (( $1 % 1024 == 0 )); then
        echo "$(( $1 / 1024 )) GiB"
    else
        awk -v m="$1" 'BEGIN { printf "%.1f GiB\n", int(m * 10 / 1024) / 10 }'
    fi
}

# KiB and bytes → GiB, as fmt_gib shows it
fmt_kib() { fmt_gib "$(( ${1:-0} / 1024 ))"; }
fmt_bytes() { fmt_gib "$(( ${1:-0} / 1048576 ))"; }

# MiB → the shortest SIZE that means it: "18G", or "4608M"
mib_size() {
    if (( $1 % 1024 == 0 )); then echo "$(( $1 / 1024 ))G"; else echo "$1M"; fi
}

# sha256_file FILE: FILE's SHA-256 (lowercase hex) on stdout. Read from stdin, so the file name
# can't change sha256sum's output.
sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum < "$1" | awk '{print $1}'
    else
        shasum -a 256 < "$1" | awk '{print $1}'
    fi
}

# Temporary files and folders, removed when setup.sh exits (errors and Ctrl+C included)
CLEANUP_PATHS=()
# setup.sh's private folder, from make_temp_dir. Empty here, so a TEMP_DIR in the environment is
# never taken for it (a dry run would delete that folder). Likewise load_vm_hostnames' note that it
# warned already, which would hide its warning.
TEMP_DIR=""
VM_LIST_WARNED=""
cleanup() {
    local path
    for path in ${CLEANUP_PATHS[@]+"${CLEANUP_PATHS[@]}"}; do
        rm -rf "$path"
    done
}

# on_signal NAME NUMBER: Ctrl+C (INT), a closed terminal (HUP), a closed pipe (PIPE, e.g.
# ./setup.sh --dry-run | head) or kill (TERM): removes the temporary files, then ends setup.sh by
# the same signal, so whatever started it sees why (exit status 128 + NUMBER in a shell). With a
# closed pipe, bash first prints one "write error: Broken pipe": the write fails before the trap
# runs. Without the trap, the temporary files would stay.
on_signal() {
    trap - EXIT HUP INT PIPE TERM
    cleanup
    trap - "$1"
    kill -s "$1" "$$" 2>/dev/null
    exit $(( 128 + $2 ))
}

# Runs cleanup however setup.sh ends. (The numbers are the same on Linux and macOS.)
set_cleanup_traps() {
    trap cleanup EXIT
    trap 'on_signal HUP 1' HUP
    trap 'on_signal INT 2' INT
    trap 'on_signal PIPE 13' PIPE
    trap 'on_signal TERM 15' TERM
}

# make_temp_dir: sets TEMP_DIR to a private folder, made on the first call and removed when setup.sh
# exits; later calls keep it. It sets a variable rather than printing the path: a command
# substitution runs in a subshell, which couldn't add to CLEANUP_PATHS.
make_temp_dir() {
    local base="${TMPDIR:-/tmp}"
    [ -z "${TEMP_DIR:-}" ] || return 0
    TEMP_DIR="$(mktemp -d "${base%/}/sandbox-vm.XXXXXX")" || die "Couldn't create a temporary folder in $base."
    CLEANUP_PATHS+=("$TEMP_DIR")
}
