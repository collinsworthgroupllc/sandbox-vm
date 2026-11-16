# shellcheck shell=bash
# Small helpers (quoting, cleaning the VM's text, paging, hosts, URLs, names, the branch)
# and the setup checks (the tools it needs, settings files, the repo).
# Part of sandbox-git, which sources it.

# Quotes $1 for a POSIX shell: 'it'\''s'.
sq() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# $1 as it should appear in a command the user may copy and paste: as-is when it's plain, else
# quoted. Branch names can hold ; | $( ) and quotes, and the agent can pick them.
shq() {
    local plain='^[A-Za-z0-9._/@%+=:,-]+$'
    if [[ $1 =~ $plain ]]; then printf '%s' "$1"; else sq "$1"; fi
}

# clean [strip-color|diff-color] < TEXT: text from the VM, made safe to show in a terminal (see
# host/sandbox-git/clean.py)
clean() { python3 -I "$SANDBOX_GIT_LIB/clean.py" "$@"; }

# show_list FILE LIMIT: prints FILE, a list already made safe to show, with at most LIMIT lines under
# each heading ("  NAME:", as in review.txt; a list without headings counts as one), then how many
# more there are and that FILE has them. Every list fetch shortens on screen is in full in a file.
show_list() {
    awk -v limit="$2" -v name="${1##*/}" '
        function more() { if (n > limit) printf "%s... and %d more, in %s\n", pad, n - limit, name }
        /^  [^ ].*:$/ { more(); n = 0; pad = "      "; print; next }
        { n++; if (n <= limit) print }
        END { more() }
    ' "$1"
}

# Shows stdin in a pager when stdout is a terminal. The text is already cleaned; LESSSECURE and the
# empty LESSOPEN keep less from running commands or input preprocessors.
page() {
    if [ -t 1 ] && command -v less >/dev/null 2>&1; then
        LESSSECURE=1 LESSOPEN='' LESSCLOSE='' LESS=-FRX less
    else
        cat
    fi
}

# Yes if $1 is an IPv4 address (what --vm accepts from libvirt or UTM, which may have it from the VM).
is_ipv4() {
    local re='^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$' i
    [[ $1 =~ $re ]] || return 1
    for i in 1 2 3 4; do
        [ "${BASH_REMATCH[$i]}" -le 255 ] || return 1
    done
}

# Prints ADDRESS (an IPv4/IPv6 address, [IPv6] or a host name) without brackets, or fails. It ends
# up on ssh's command line, so it must not be able to look like an option.
valid_host() {
    local h="$1" re_name='^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$' re_v6='^[0-9A-Fa-f:.]+$'
    case "$h" in \[*\]) h="${h#\[}"; h="${h%\]}" ;; esac
    if [[ $h == *:* ]]; then
        [[ $h =~ $re_v6 ]] || return 1
    else
        [[ $h =~ $re_name ]] || return 1
    fi
    printf '%s\n' "$h"
}

# The host part of a URL: IPv6 addresses go in brackets.
url_host() {
    if [[ $1 == *:* ]]; then printf '[%s]\n' "$1"; else printf '%s\n' "$1"; fi
}

# Prints DIR (a folder in the VM) as ~/path or /path, or fails. Relative folders are in sb-agent's
# home. Only plain characters, so the ssh:// URL needs no escaping.
normalize_vm_dir() {
    local d="$1" re='^(~/|/)[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$'
    d="${d%/}"
    # shellcheck disable=SC2088  # a literal ~: git and sb-agent's shell expand it in the VM
    case "$d" in
      "~/"*|/*) ;;
      *) d="~/$d" ;;
    esac
    [[ $d =~ $re ]] || return 1
    case "/$d/" in */../*|*/./*) return 1 ;; esac
    printf '%s\n' "$d"
}

# Folder name → a safe default repo name for the VM (other characters become '-').
safe_name() {
    local n
    n="$(printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-')"
    n="${n#"${n%%[!.-]*}"}"        # no leading dots or dashes
    [ -n "$n" ] || n=repo
    printf '%s\n' "$n"
}

# ~/x ↔ the path part of ssh://sb-agent@ADDRESS/~/x (git expands the ~ in the VM).
# shellcheck disable=SC2088  # a literal ~, as above
dir_to_url_path() { case "$1" in "~/"*) printf '/%s\n' "$1" ;; *) printf '%s\n' "$1" ;; esac; }
url_path_to_dir() { case "$1" in "/~/"*) printf '%s\n' "${1#/}" ;; *) printf '%s\n' "$1" ;; esac; }

# The current branch's name, or fails on a detached HEAD. Not --short: that prints heads/main when
# a tag (or remote) is also called main.
current_branch() {
    local ref
    ref="$(git symbolic-ref -q HEAD)" || return 1
    case "$ref" in
      refs/heads/*) printf '%s\n' "${ref#refs/heads/}" ;;
      *) return 1 ;;
    esac
}

# same_files A B: whether commits A and B hold the same files: the same tree. Only the trees' hashes
# are compared, so it costs nothing even for a git bomb. False if B is empty.
same_files() {
    [ -n "$2" ] && [ "$(git rev-parse -q --verify "$1^{tree}")" = "$(git rev-parse -q --verify "$2^{tree}")" ]
}

# Dies unless $1 is a usable branch name.
check_branch() {
    case "$1" in
      -*) die "'$1' isn't a branch name (it starts with '-')." ;;
    esac
    git check-ref-format "refs/heads/$1" || die "'$1' isn't a valid git branch name."
}

# ---------------------------------------------------------------------------------------------------
# Setup checks

require_tools() {
    command -v git >/dev/null 2>&1 || die "git isn't installed on this host."
    command -v ssh >/dev/null 2>&1 || die "ssh isn't installed on this host."
    if ! command -v python3 >/dev/null 2>&1 || ! python3 -I -c 'import sys' >/dev/null 2>&1; then
        die "python3 isn't installed (sandbox-git uses it to show the VM's text safely). macOS: xcode-select --install. Linux: sudo apt install python3."
    fi
    # git parses everything the VM sends, so an old git is a real risk. Distributions backport
    # fixes without changing the version, so this only catches the clearly old ones.
    local v major minor
    v="$(git version | sed -n 's/^git version \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')"
    major="${v% *}"; minor="${v#* }"
    if [ -n "$v" ] && { [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 39 ]; }; }; then
        warn "This host's git is $(git version | sed 's/^git version //'). Update git: it parses everything the VM sends, and older versions have known security bugs."
    fi
}

# Prints the scanner config file $2 (set by environment variable $1) as an absolute path, since the
# scanners run in the temp folder; nothing when $2 is empty. Dies if it isn't a readable file.
settings_path() {
    [ -n "$2" ] || return 0
    [ -f "$2" ] && [ -r "$2" ] || die "$1 names '$2', which isn't a readable file."
    case "$2" in /*) printf '%s\n' "$2" ;; *) printf '%s/%s\n' "$PWD" "$2" ;; esac
}

# cd to the top of the repo the user is in.
enter_repo() {
    local top
    top="$(git rev-parse --show-toplevel 2>/dev/null)" ||
        die "Run sandbox-git inside the git repo you want to share with the VM (cd into it first)."
    [ -n "$top" ] || die "This is a bare repo; run sandbox-git in a repo with a working tree."
    cd "$top"
    REPO_TOP="$top"
}
