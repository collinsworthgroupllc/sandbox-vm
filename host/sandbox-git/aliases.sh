# shellcheck shell=bash
# The shell commands init writes (aliases.sh), and remove takes out.
# Part of sandbox-git, which sources it.

#
# pullAgent<Repo> [BRANCH] (sandbox-git fetch) and push<Hosting><Repo> [BRANCH] (git push to origin,
# else the first other remote) for each repo, e.g. pullAgentMyapp and pushGithubMyapp, and scanRepo
# for whichever repo you're in. ALIASES_FILE holds them: a header block between "# >>> sandbox-git"
# and "# <<< sandbox-git" lines, then a block per repo between "# >>> REPO" and "# <<< REPO" lines.
# init and remove rewrite only the header and their own repo's block: the user's edits stay.

# Words → CamelCase, letters and digits only: my-app → MyApp
camel() {
    local word out=""
    for word in $(printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9' ' '); do
        out="$out$(printf '%s' "${word:0:1}" | tr '[:lower:]' '[:upper:]')${word:1}"
    done
    printf '%s\n' "$out"
}

# A remote's name in the commands: Agent for the VM, origin after its hosting service when that's a
# well-known one, any other remote after its own name
remote_label() {
    local url
    if [ "$1" = "$REMOTE" ]; then echo Agent; return 0; fi
    if [ "$1" = origin ]; then
        url="$(git config --get remote.origin.url | tr '[:upper:]' '[:lower:]')" || url=""
        case "$url" in
          *github*) echo Github; return 0 ;;
          *gitlab*) echo Gitlab; return 0 ;;
          *bitbucket*) echo Bitbucket; return 0 ;;
          *codeberg*) echo Codeberg; return 0 ;;
        esac
    fi
    camel "$1"
}

# The header block: what the commands are, that they're the user's to change, and scanRepo
aliases_header() {
    cat <<'EOF'
# >>> sandbox-git
# ==================================================================================================
#  THESE COMMANDS ARE A STARTING POINT: CHANGE THEM, OR ADD YOUR OWN, RIGHT HERE IN THIS FILE.
#  sandbox-git init and remove rewrite only the blocks between "# >>>" and "# <<<" lines. To change
#  one of their commands, move it out of its block and edit it there: init then leaves it alone.
# ==================================================================================================
# Written by sandbox-git, and loaded by your shell's startup file. BRANCH defaults to the current one.
#   pullAgent<Repo> [BRANCH]       the agent's commits from the VM: sandbox-git fetch (scans, never merges)
#   push<Hosting><Repo> [BRANCH]   to your git hosting: git push to origin, else the first other remote
#   scanRepo                       vulnerability-scanning.sh on the repo you're in
EOF
    # shellcheck disable=SC2016  # expanded when scanRepo runs
    printf 'scanRepo() { local top; top="$(git rev-parse --show-toplevel)" || return 1; (cd "$top" && %s); }\n' \
        "$(sq "$SANDBOX_VM_DIR/vulnerability-scanning.sh")"
    echo "# <<< sandbox-git"
}

# The command names in ALIASES_FILE outside this repo's block: other repos', scanRepo, the user's own
other_alias_names() {
    [ -f "$ALIASES_FILE" ] || return 0
    ME="$REPO_TOP" awk 'BEGIN { me = ENVIRON["ME"] }
        /^# >>> / { repo = substr($0, 7); next }
        /^# <<< / { repo = ""; next }
        repo != me && /^[A-Za-z0-9_]+[[:space:]]*\(\)/ { sub(/[[:space:]]*\(\).*/, ""); print }' "$ALIASES_FILE"
}

# Sets ALIAS_BLOCK (this repo's block), ALIAS_NAMES (its commands, described) and ALIAS_FETCH (the
# VM's pull command). A name that's taken (another repo with the same folder name, or the user's own
# command) is left out, with a warning.
build_aliases() {
    local repo repo_q hosting verb name taken
    repo="$(camel "$(basename "$REPO_TOP")")"
    [ -n "$repo" ] || repo=Repo
    repo_q="$(sq "$REPO_TOP")"
    if git config --get remote.origin.url >/dev/null 2>&1; then
        hosting=origin
    else
        hosting="$(git remote | grep -vx "$REMOTE" | head -n 1 || true)"
    fi
    taken=" $(other_alias_names | tr '\n' ' ') "
    ALIAS_NAMES=""; ALIAS_FETCH=""
    ALIAS_BLOCK="# >>> $REPO_TOP"$'\n'
    for verb in pull push; do
        if [ "$verb" = pull ]; then
            name="pullAgent$repo"
        elif [ -n "$hosting" ]; then
            name="push$(remote_label "$hosting")$repo"
        else
            continue
        fi
        case "$taken" in
          *" $name "*)
            warn "There's already a command called $name (another repo's, or your own), so init leaves it as it is."
            continue ;;
        esac
        if [ "$verb" = pull ]; then
            ALIAS_FETCH="$name"
            ALIAS_NAMES="$name (sandbox-git fetch)"
            ALIAS_BLOCK="$ALIAS_BLOCK$name() { (cd $repo_q && $(sq "$SELF") fetch \"\$@\"); }"$'\n'
        else
            ALIAS_NAMES="$ALIAS_NAMES${ALIAS_NAMES:+, }$name (git push $hosting)"
            ALIAS_BLOCK="$ALIAS_BLOCK$name() { git -C $repo_q push $(sq "$hosting") \"\${1:-HEAD}\"; }"$'\n'
        fi
    done
    ALIAS_BLOCK="$ALIAS_BLOCK# <<< $REPO_TOP"$'\n'
}

# Rewrites ALIASES_FILE: the header block, everything else in it but this repo's block (blank lines
# squeezed), then $1 (this repo's new block, if any).
rewrite_aliases() {
    local tmp kept=""
    mkdir -p "$(dirname "$ALIASES_FILE")"
    if [ -f "$ALIASES_FILE" ]; then
        kept="$(ME="$REPO_TOP" awk 'BEGIN { me = ENVIRON["ME"] }
            /^# >>> / && skip == "" {
                name = substr($0, 7)
                if (name == me || name == "sandbox-git") { skip = "# <<< " name; next }
            }
            skip != "" { if ($0 == skip) skip = ""; next }
            /^[[:space:]]*$/ { if (n) blank = 1; next }
            { if (blank) print ""; blank = 0; n++; print }' "$ALIASES_FILE")"
    fi
    tmp="$(mktemp "$ALIASES_FILE.XXXXXX")"
    {
        aliases_header
        if [ -n "$kept" ]; then printf '\n%s\n' "$kept"; fi
        if [ -n "$1" ]; then printf '\n%s' "$1"; fi
    } >"$tmp"
    mv "$tmp" "$ALIASES_FILE"
}

# The shell's startup file
startup_file() {
    case "${SHELL:-}" in
      */zsh) echo "$HOME/.zshrc" ;;
      *) if [ "$(uname -s)" = Darwin ]; then echo "$HOME/.bash_profile"; else echo "$HOME/.bashrc"; fi ;;
    esac
}

# Succeeds if someone's at a terminal to answer
can_ask() {
    [ -t 0 ] && [ -t 1 ]
}

# offer_startup_line FIRST: has the shell's startup file load ALIASES_FILE, if you agree. It asks once,
# on the first init ever (FIRST is true), so later ones don't nag, and changes nothing if there's
# nobody at a terminal to ask. Otherwise it says what to add by hand.
offer_startup_line() {
    local first="$1" rc line answer="" here
    rc="$(startup_file)"
    here=". $(shq "$ALIASES_FILE")"
    if grep -qF "$ALIASES_FILE" "$rc" 2>/dev/null; then
        note "They're in $ALIASES_FILE, which $rc loads in new terminals. In this one: $here"
        return 0
    fi
    line="if [ -f $(sq "$ALIASES_FILE") ]; then . $(sq "$ALIASES_FILE"); fi   # sandbox-git's push/pull commands"
    if [ "$first" = true ] && can_ask; then
        echo
        printf 'Add one line to %s, so new terminals load these commands? [Y/n] ' "$rc"
        read -r answer || answer=n
        case "$answer" in
          [nN]*) ;;
          *)
            printf '\n%s\n' "$line" >>"$rc"
            note "They're in $ALIASES_FILE, which $rc now loads in new terminals. In this one: $here"
            note "To undo that, delete the line that mentions $ALIASES_FILE from $rc."
            return 0 ;;
        esac
    fi
    note "They're in $ALIASES_FILE, and $rc wasn't changed. In this terminal: $here"
    note "To load them in new terminals too, add this line to $rc:"
    note "  $line"
}

write_aliases() {
    local first=false
    case "$REPO_TOP" in
      *$'\n'*) warn "This repo's path has a line break in it, so it gets no shell commands."; return 0 ;;
    esac
    [ -f "$ALIASES_FILE" ] || first=true
    build_aliases
    rewrite_aliases "$ALIAS_BLOCK"
    ok "Shell commands for this repo: ${ALIAS_NAMES:-none}. Each takes a BRANCH (default: the current one)."
    note "And for whichever repo you're in: scanRepo (vulnerability-scanning.sh, on this host)."
    offer_startup_line "$first"
    important "They're a starting point: edit $ALIASES_FILE to change them or add your own."
}

remove_aliases() {
    [ -f "$ALIASES_FILE" ] && grep -qxF "# >>> $REPO_TOP" "$ALIASES_FILE" || return 0
    rewrite_aliases ""
    ok "Removed this repo's shell commands from $ALIASES_FILE (terminals already open keep them until closed)."
}
