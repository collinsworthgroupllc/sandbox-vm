#!/bin/bash
# In a UTF-8 locale, a range such as [0-9] or [A-Za-z] in bash's =~ also matches ², ٣ and é, so a check
# meant to reject input can let it through. Each program that uses them sets LC_COLLATE=C for itself.
#
# Sources sandbox-git and setup.sh's libraries for their functions, under a real UTF-8 locale where
# this machine has one. The VM's scripts are only read here, as they belong in the VM.

# The checks run in child shells, with their own quoting
# shellcheck disable=SC2016

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# first_check FILE: the number of FILE's first line with =~ that isn't a comment, or nothing
first_check() {
    grep -n '=~' "$REPO_DIR/$1" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n 1 | cut -d: -f1
}

# --- Each program sets it, before its first check ---
# The programs are the shell scripts outside tests/ that start with #! and use =~. The libraries
# that use it are all in host/, sourced by setup.sh or sandbox-git. host/common.sh sets it for
# setup.sh, and sandbox-git sets it for itself.
programs="sandbox-git host/common.sh"
while IFS= read -r file; do
    case "$file" in tests/*) continue ;; esac
    [ -n "$(first_check "$file")" ] || continue
    case "$(head -n 1 "$REPO_DIR/$file")" in
        '#!'*) programs="$programs $file" ;;
        *) case "$file" in
               host/*) ;;
               *) bad "$file uses =~, but no program sets LC_COLLATE=C for it" ;;
           esac ;;
    esac
done < <("$BASH" "$REPO_DIR/tests/shell-files.sh")
for file in $programs; do
    setting="$(grep -nx 'LC_COLLATE=C' "$REPO_DIR/$file" | head -n 1 | cut -d: -f1)"
    first="$(first_check "$file")"
    if [ -z "$setting" ]; then
        bad "$file doesn't set LC_COLLATE=C"
    elif [ -n "$first" ] && [ "$first" -lt "$setting" ]; then
        bad "$file runs a check on line $first, before it sets LC_COLLATE=C"
    fi
    grep -q 'export LANG="$LC_ALL"; unset LC_ALL' "$REPO_DIR/$file" ||
        bad "$file doesn't step around a user's LC_ALL, which would override LC_COLLATE"
done

# --- The real checks, under a locale where this matters ---
UTF8="$(locale -a 2>/dev/null | grep -iE '^en_US\.utf-?8$' | head -n 1)"
if [ -z "$UTF8" ]; then
    echo "real checks skipped: this machine has no en_US.UTF-8 locale"
else
    cat >"$T/checks.sh" <<'EOF'
export HOME="$T/home"
mkdir -p "$HOME"
REPO_DIR="$REPO"
. "$REPO_DIR/sandbox-git"
set +e +o pipefail
no() { if "$@" >/dev/null 2>&1; then echo "FAILED: accepted: ${*: -1}"; fi; }
yes() { "$@" >/dev/null 2>&1 || echo "FAILED: refused: ${*: -1}"; }
matches() { [[ "$1" =~ $2 ]]; }

no is_ipv4 '٣.٣.٣.٣'
no is_ipv4 '１.２.３.４'
yes is_ipv4 10.0.0.1
no valid_host 'café'
no valid_host 'ünï.local'
yes valid_host vm.local
yes valid_host 10.0.0.1
no matches 'café' "$NAME_RE"
yes matches 'cafe' "$NAME_RE"

# setup.sh's side
. "$REPO_DIR/host/common.sh"
set +e +o pipefail
no valid_name 'café'
yes valid_name 'xubuntu26-sb1'
no matches '²' '^[0-9]+$'
yes matches '5' '^[0-9]+$'

# A user's LC_ALL is moved, not lost
[ -z "${LC_ALL:-}" ] || echo "FAILED: LC_ALL is still set"
[ "$LANG" = "$WANT_LANG" ] || echo "FAILED: LANG is '$LANG', wanted '$WANT_LANG'"
# Programs it starts keep their text encoding: only this shell's ranges changed
[ -z "$(env | grep '^LC_COLLATE=' || true)" ] || echo "FAILED: LC_COLLATE reached the programs it starts"
[ "$(locale 2>/dev/null | sed -n 's/^LC_CTYPE="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p')" = "$WANT_LANG" ] ||
    echo "FAILED: the programs it starts lost their locale"
EOF
    for how in LANG LC_ALL; do
        if [ "$how" = LANG ]; then
            env -u LC_ALL -u LC_COLLATE -u LC_CTYPE LANG="$UTF8" WANT_LANG="$UTF8" T="$T" REPO="$REPO_DIR" \
                "$BASH" "$T/checks.sh" >"$T/out" 2>&1
        else
            env -u LC_COLLATE -u LC_CTYPE LANG=C LC_ALL="$UTF8" WANT_LANG="$UTF8" T="$T" REPO="$REPO_DIR" \
                "$BASH" "$T/checks.sh" >"$T/out" 2>&1
        fi
        if grep -q FAILED "$T/out"; then
            sed "s/^FAILED: /FAILED: with $how set: /" "$T/out" | grep FAILED | cut -c1-120
            FAILED=1
        fi
    done
fi

[ "$FAILED" -eq 0 ] || exit 1
[ -n "$UTF8" ] || exit 77
echo "locale: ok"
