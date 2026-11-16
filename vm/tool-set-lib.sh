# shellcheck shell=bash
# What the per-user dev-tools scripts share. Each sources it from its own folder; it only defines
# functions. The first-run setup reruns a script when that script changes, not when this file does.

# require_sb_agent WHAT: stops unless this runs as sb-agent. AI agents run only as sb-agent: sb-admin
# has sudo, and sb-agent's firewall doesn't apply to it. WHAT finishes the sentence "WHAT belong in
# sb-agent's account only".
require_sb_agent() {
    if [ "$(id -un)" != "sb-agent" ]; then
        echo "Error: run this as sb-agent, not $(id -un). $1 belong in sb-agent's account only:"
        echo "it has no sudo and its firewall keeps it away from your network."
        exit 1
    fi
}

# bashrc_block NAME TEXT: makes TEXT the block NAME in ~/.bashrc, between "# >>> NAME >>>" and
# "# <<< NAME <<<", replacing the block from an earlier run, so changes to a script reach it. A block
# goes above Android's, which must stay last because SDKMAN has to be loaded last; Android's own goes
# at the end. The file is rewritten in place, so a symlinked ~/.bashrc stays one. With a third
# argument, drop, it only removes the block (see bashrc_drop_block).
bashrc_block() {
    local file="$HOME/.bashrc" tmp
    touch "$file"
    tmp="$(mktemp)"
    NAME="$1" TEXT="$2" HOW="${3:-}" awk '
        BEGIN {
            begin = "# >>> " ENVIRON["NAME"] " >>>"
            end = "# <<< " ENVIRON["NAME"] " <<<"
            block = begin "\n" ENVIRON["TEXT"] "\n" end
            last = "# >>> sb dev-tools android >>>"
            # A dropped block is never written back
            placed = (ENVIRON["HOW"] == "drop")
        }
        # The old block is held until its end line. With no end line, only its begin line goes: the
        # lines after it are the rest of the file, not the block
        skipping { if ($0 == end) { skipping = 0; n = 0 } else held[++n] = $0; next }
        $0 == begin { skipping = 1; n = 0; next }
        $0 == last && !placed { print block; placed = 1 }
        { print }
        END {
            for (i = 1; skipping && i <= n; i++) {
                if (held[i] == last && !placed) { print block; placed = 1 }
                print held[i]
            }
            if (!placed) print block
        }' "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
}

# bashrc_drop_block NAME: removes the block NAME from ~/.bashrc, in place like bashrc_block. For a
# block in the same form that an installer adds.
bashrc_drop_block() {
    bashrc_block "$1" "" drop
}

# confirm_installed NAME COMMAND: stops unless COMMAND --version runs. An installer can end without
# an error and still leave nothing behind. Stopping here, before record_stamp, makes the first-run
# setup try again at the next login.
confirm_installed() {
    if ! "$2" --version >/dev/null 2>&1; then
        echo "Error: $1's installer finished, but $2 doesn't run. Log out and back in to try again," \
            "or run this script again: $0"
        exit 1
    fi
}

# record_stamp: records this version of the running script as applied, so sb-agent's first-run setup
# doesn't run it again until it changes
record_stamp() {
    local stamp
    stamp="$HOME/.config/sb-dev-tools/$(basename "$0").sha256"
    mkdir -p "$(dirname "$stamp")"
    sha256sum "$0" | cut -d' ' -f1 >"$stamp"
}
