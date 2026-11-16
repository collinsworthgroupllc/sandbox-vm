#!/bin/bash
# Tests vm/tool-set-lib.sh, what the per-user dev-tools scripts share, and checks that they use it.
#
# The library only defines functions, so it can run here, with HOME set to a temp folder. The
# dev-tools scripts themselves belong in the VM: this only reads them.

# The library, which ShellCheck doesn't follow here, calls this stub. The single quotes hold text that
# must stay unexpanded.
# shellcheck disable=SC2016,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
LIB="$REPO_DIR/vm/tool-set-lib.sh"

SCRIPTS="dev-tools-user.sh dev-tools-claude.sh dev-tools-codex.sh dev-tools-grok.sh dev-tools-jetbrains.sh dev-tools-android.sh"

# --- The scripts use it, and the VM gets it ---
if [ ! -f "$LIB" ]; then
    bad "vm/tool-set-lib.sh doesn't exist"
fi
for name in $SCRIPTS; do
    file="$REPO_DIR/vm/$name"
    grep -q '^\. "$(dirname "$0")/tool-set-lib.sh"$' "$file" || bad "$name doesn't source the library"
    grep -q '^record_stamp$' "$file" || bad "$name doesn't record its stamp"
    if grep -q 'sha256sum "$0"' "$file"; then bad "$name still has its own stamp code"; fi
    if grep -q 'BLOCK=' "$file"; then bad "$name still edits ~/.bashrc itself"; fi
done
for name in claude codex grok jetbrains android; do
    grep -q '^require_sb_agent ' "$REPO_DIR/vm/dev-tools-$name.sh" || bad "dev-tools-$name.sh doesn't check its user"
done
grep -q 'tool-set-lib.sh  *\/usr\/local\/lib\/sandbox-vm\/tool-set-lib.sh' "$REPO_DIR/vm/install-into-target.sh" ||
    bad "the VM's install doesn't install the library"
grep -q 'LIB_DIR/tool-set-lib.sh' "$REPO_DIR/vm/verify-vm.sh" || bad "verify-vm doesn't check for the library"

if [ "$FAILED" -ne 0 ]; then
    exit 1
fi

# shellcheck source=/dev/null
. "$LIB"
HOME="$T/home"
mkdir "$HOME"
RC="$HOME/.bashrc"

# blocks NAME: how many times this block is in ~/.bashrc
blocks() { grep -cxF -- "# >>> $1 >>>" "$RC"; }

# --- bashrc_block ---
bashrc_block "sb dev-tools claude" 'export ONE=1'
[ -f "$RC" ] || bad "bashrc_block didn't create ~/.bashrc"
printf '# >>> sb dev-tools claude >>>\nexport ONE=1\n# <<< sb dev-tools claude <<<\n' >"$T/want"
cmp -s "$RC" "$T/want" || bad "a new block isn't what was asked for"

# A second run changes nothing
cp "$RC" "$T/before"
bashrc_block "sb dev-tools claude" 'export ONE=1'
cmp -s "$RC" "$T/before" || bad "a repeat run changed ~/.bashrc"

# A changed block replaces the old one
bashrc_block "sb dev-tools claude" 'export TWO=2'
[ "$(blocks "sb dev-tools claude")" -eq 1 ] || bad "a changed block was added, not replaced"
if grep -q ONE "$RC"; then bad "the old block's text is still there"; fi

# Your own lines stay, whichever side of a block they're on
printf 'alias ll="ls -l"\n# >>> sb dev-tools x >>>\nold\n# <<< sb dev-tools x <<<\nexport MINE=1\n' >"$RC"
bashrc_block "sb dev-tools x" 'new'
grep -qxF 'alias ll="ls -l"' "$RC" || bad "a line before the block went"
grep -qxF 'export MINE=1' "$RC" || bad "a line after the block went"
if grep -qx old "$RC"; then bad "the old text is still there"; fi

# A block whose end line is missing loses only its begin line: the rest of the file stays, and
# Android's block stays last
printf 'mine\n# >>> sb dev-tools x >>>\nexport HALF=1\nexport MINE=2\n# >>> sb dev-tools android >>>\nsdkman\n# <<< sb dev-tools android <<<\n' >"$RC"
bashrc_block "sb dev-tools x" 'new'
for line in mine 'export HALF=1' 'export MINE=2' sdkman; do
    grep -qxF -- "$line" "$RC" || bad "a block with no end line took '$line' with it"
done
[ "$(blocks "sb dev-tools x")" -eq 1 ] || bad "a block with no end line wasn't replaced by one block"
[ "$(tail -n 1 "$RC")" = "# <<< sb dev-tools android <<<" ] || bad "a block with no end line put Android's block before the new one"
printf 'mine\n# >>> sb dev-tools x >>>\nexport MINE=2\n' >"$RC"
bashrc_drop_block "sb dev-tools x"
grep -qxF 'export MINE=2' "$RC" || bad "dropping a block with no end line took the rest of the file"

# Android's block has to stay last
printf 'mine\n# >>> sb dev-tools android >>>\nsdkman\n# <<< sb dev-tools android <<<\n' >"$RC"
bashrc_block "sb dev-tools claude" 'claude'
[ "$(tail -n 1 "$RC")" = "# <<< sb dev-tools android <<<" ] || bad "a new block went after Android's"
[ "$(sed -n 2p "$RC")" = "# >>> sb dev-tools claude >>>" ] || bad "a new block didn't go right above Android's"
cp "$RC" "$T/before"
bashrc_block "sb dev-tools claude" 'claude'
cmp -s "$RC" "$T/before" || bad "a repeat run above Android's block moved something"

# Android's own run puts it last, whatever has been added since
printf 'added since\n' >>"$RC"
bashrc_block "sb dev-tools android" 'sdkman again'
[ "$(tail -n 1 "$RC")" = "# <<< sb dev-tools android <<<" ] || bad "Android's block isn't last after its own run"
[ "$(blocks "sb dev-tools android")" -eq 1 ] || bad "Android's block is there twice"

# Text stays exactly as given, whatever's in it
: >"$RC"
text='case ":$PATH:" in *":$HOME/.local/bin:"*) ;; esac
a\nb & "quoted" `backticks` $(not run) 100%'
bashrc_block "sb dev-tools y" "$text"
{ printf '# >>> sb dev-tools y >>>\n%s\n# <<< sb dev-tools y <<<\n' "$text"; } >"$T/want"
cmp -s "$RC" "$T/want" || bad "the block's text changed on the way in"

# A symlinked ~/.bashrc, from a dotfiles manager, stays a symlink
rm "$RC"
printf 'mine\n' >"$T/dotfile"
ln -s "$T/dotfile" "$RC"
bashrc_block "sb dev-tools z" 'z'
[ -L "$RC" ] || bad "a symlinked ~/.bashrc was replaced by a file"
grep -qx z "$T/dotfile" || bad "the block didn't reach the symlink's target"

# --- bashrc_drop_block ---
# It removes only that block, and the symlink stays
printf 'mine\n# >>> grok installer >>>\nexport PATH=grok\n# <<< grok installer <<<\nafter\n' >"$T/dotfile"
bashrc_drop_block "grok installer"
[ -L "$RC" ] || bad "bashrc_drop_block replaced a symlinked ~/.bashrc with a file"
printf 'mine\nafter\n' >"$T/want"
cmp -s "$T/dotfile" "$T/want" || bad "bashrc_drop_block didn't remove just the block: $(cat "$T/dotfile")"
# Without the block, nothing changes
bashrc_drop_block "grok installer"
cmp -s "$T/dotfile" "$T/want" || bad "bashrc_drop_block changed a ~/.bashrc without the block"
# No script edits ~/.bashrc with sed -i, which would replace a symlink with a file
for name in $SCRIPTS; do
    if grep -q 'sed -i.*bashrc' "$REPO_DIR/vm/$name"; then bad "$name edits ~/.bashrc with sed -i"; fi
done

# --- require_sb_agent ---
id() { echo "$WHO"; }
WHO=sb-agent
(require_sb_agent "AI agents") >"$T/out" 2>&1 || bad "require_sb_agent stopped sb-agent"
[ ! -s "$T/out" ] || bad "require_sb_agent printed something for sb-agent"
WHO=sb-admin
if (require_sb_agent "Tools like this") >"$T/out" 2>&1; then
    bad "require_sb_agent let sb-admin through"
fi
grep -q "run this as sb-agent, not sb-admin. Tools like this belong in" "$T/out" || bad "require_sb_agent's message is wrong"

# --- record_stamp ---
if command -v sha256sum >/dev/null 2>&1; then
    printf 'a script\n' >"$T/dev-tools-test.sh"
    HOME="$T/home" bash -c ". '$LIB'; record_stamp" "$T/dev-tools-test.sh"
    want="$(sha256sum "$T/dev-tools-test.sh" | cut -d' ' -f1)"
    [ "$(cat "$T/home/.config/sb-dev-tools/dev-tools-test.sh.sha256" 2>/dev/null)" = "$want" ] ||
        bad "record_stamp didn't record the running script's checksum"
fi

# --- confirm_installed: only a tool that runs counts as installed ---
mkdir -p "$T/bin"
printf '#!/bin/sh\necho 1.0\n' >"$T/bin/runs"
printf '#!/bin/sh\nexit 1\n' >"$T/bin/broken"
chmod +x "$T/bin/runs" "$T/bin/broken"
( confirm_installed "A tool" "$T/bin/runs" ) >"$T/out" 2>&1 || bad "confirm_installed stopped for a tool that runs: $(cat "$T/out")"
for tool in broken missing; do
    if ( confirm_installed "A tool" "$T/bin/$tool" ) >"$T/out" 2>&1; then
        bad "confirm_installed passed a $tool tool"
    fi
    grep -q "A tool's installer finished, but $T/bin/$tool doesn't run" "$T/out" || bad "confirm_installed, $tool: $(cat "$T/out")"
done
# Each CLI script confirms its tool before it records its stamp
for spec in "claude:\$HOME/.local/bin/claude" "codex:\$HOME/.local/bin/codex" "grok:\$GROK_BIN/grok"; do
    name="${spec%%:*}" bin="${spec#*:}"
    file="$REPO_DIR/vm/dev-tools-$name.sh"
    confirm_at="$(grep -n "^confirm_installed \"[^\"]*\" \"$bin\"$" "$file" | cut -d: -f1)"
    stamp_at="$(grep -n '^record_stamp$' "$file" | cut -d: -f1)"
    if [ -z "$confirm_at" ] || [ -z "$stamp_at" ] || [ "$confirm_at" -ge "$stamp_at" ]; then
        bad "dev-tools-$name.sh doesn't confirm $bin runs before it records its stamp"
    fi
done
# dev-tools-user.sh stops before its stamp unless Podman's socket is on
user="$REPO_DIR/vm/dev-tools-user.sh"
if ! grep -A1 '^    if systemctl --user enable --now podman.socket; then$' "$user" | grep -q 'PODMAN_OK=true'; then
    bad "dev-tools-user.sh doesn't record that Podman's socket is on"
fi
guard_at="$(grep -n '^if \[ "\$PODMAN_OK" != true \]; then$' "$user" | cut -d: -f1)"
stamp_at="$(grep -n '^record_stamp$' "$user" | cut -d: -f1)"
if [ -z "$guard_at" ] || [ -z "$stamp_at" ] || [ "$guard_at" -ge "$stamp_at" ] ||
        ! sed -n "${guard_at},${stamp_at}p" "$user" | grep -q '^    exit 1$'; then
    bad "dev-tools-user.sh records its stamp when Podman's socket couldn't be turned on"
fi

[ "$FAILED" -eq 0 ] && echo "tool set library: ok"
exit "$FAILED"
