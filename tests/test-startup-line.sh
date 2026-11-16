#!/bin/bash
# sandbox-git init changes your shell's startup file only if you agree. It asks only at the first
# init. With nobody there to ask, it leaves the file alone.
#
# Sources sandbox-git for its functions with HOME set to a temp folder first, so the real startup
# files are out of reach. can_ask is stubbed, as a test has no terminal to answer at.

# sandbox-git, which ShellCheck doesn't follow here, calls this stub and reads these variables
# shellcheck disable=SC2034,SC2154,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
export HOME="$T/home with a space"
mkdir -p "$HOME"
unset XDG_CONFIG_HOME
# zsh: one startup file on every host (bash's differs between Linux and a Mac)
export SHELL=/bin/zsh
RC="$HOME/.zshrc"

# shellcheck source=/dev/null
. "$REPO_DIR/sandbox-git"
# sandbox-git sets these, and this test checks failures itself
set +e +o pipefail
trap 'rm -rf "$T"' EXIT

if ! declare -F offer_startup_line >/dev/null; then
    bad "sandbox-git has no offer_startup_line"
    exit 1
fi

CAN_ASK=true
can_ask() { [ "$CAN_ASK" = true ]; }

# offer FIRST ANSWER: runs it with ANSWER typed; the output is in $T/out
offer() {
    printf '%b' "$2" | offer_startup_line "$1" >"$T/out" 2>&1
}
says() { grep -qF -- "$1" "$T/out" || bad "$2: no \"$1\" in: $(cut -c1-120 "$T/out" | head -n 4)"; }
hasnt() { if grep -qF -- "$1" "$T/out"; then bad "$2: shouldn't say \"$1\""; fi; }
fresh() { rm -f "$RC"; }

# --- The first init asks ---
fresh
offer true 'y\n'
says "[Y/n]" "yes"
says "$RC" "yes"
[ "$(grep -cF "$ALIASES_FILE" "$RC")" -eq 1 ] || bad "yes: no line added"
says "delete the line" "yes: how to undo it"

fresh
offer true '\n'
grep -qF "$ALIASES_FILE" "$RC" 2>/dev/null || bad "Enter: yes is the default"

fresh
offer true 'n\n'
[ ! -e "$RC" ] || bad "no: the file was created"
says "add this line to" "no: how to do it by hand"
says "$ALIASES_FILE" "no: the line to add"

fresh
offer true 'No\n'
[ ! -e "$RC" ] || bad "No: the file was created"

# Ctrl+D at the prompt is a no
fresh
offer true ''
[ ! -e "$RC" ] || bad "no answer at all: the file was created"

# --- What's in the file stays ---
printf 'export MINE=1\n# no newline after this' >"$RC"
cp "$RC" "$T/before"
offer true 'y\n'
head -c "$(wc -c <"$T/before")" "$RC" | cmp -s - "$T/before" || bad "yes: changed what was already in the file"
grep -qF "$ALIASES_FILE" "$RC" || bad "yes: no line added to an existing file"

printf 'export MINE=1\n' >"$RC"
cp "$RC" "$T/before"
offer true 'n\n'
cmp -s "$RC" "$T/before" || bad "no: changed an existing file"

# A symlinked startup file, from a dotfiles manager, stays a symlink
fresh
printf 'mine\n' >"$T/dotfile"
ln -s "$T/dotfile" "$RC"
offer true 'y\n'
[ -L "$RC" ] || bad "yes: a symlinked startup file was replaced"
grep -qF "$ALIASES_FILE" "$T/dotfile" || bad "yes: the line didn't reach the symlink's target"

# --- Later inits don't ask ---
fresh
offer false 'y\n'
hasnt "[Y/n]" "a later init"
[ ! -e "$RC" ] || bad "a later init changed the startup file"
says "add this line to" "a later init: how to do it by hand"

# --- With nobody there, nothing changes ---
CAN_ASK=false
fresh
offer true 'y\n'
hasnt "[Y/n]" "no terminal"
[ ! -e "$RC" ] || bad "no terminal: the startup file changed"
says "add this line to" "no terminal: how to do it by hand"
CAN_ASK=true

# --- Already there: nothing to ask, whatever the run ---
fresh
offer true 'y\n'
cp "$RC" "$T/before"
for first in true false; do
    offer "$first" 'y\n'
    hasnt "[Y/n]" "already there"
    cmp -s "$RC" "$T/before" || bad "already there: the file changed"
    says "$RC" "already there"
done

# --- The line does what it says, with a space in the path ---
mkdir -p "$(dirname "$ALIASES_FILE")"
echo 'loaded=yes' >"$ALIASES_FILE"
fresh
offer true 'y\n'
[ "$(bash -c ". \"\$1\"; echo \"\$loaded\"" _ "$RC")" = yes ] || bad "the line doesn't load the file"

[ "$FAILED" -eq 0 ] && echo "startup line: ok"
exit "$FAILED"
