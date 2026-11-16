#!/bin/bash
# Adds launcher icons to the top panel, after the applications menu, for the apps the account that
# runs it can start: Firefox, Google Chrome, Terminal, Mousepad, Calculator, LibreOffice Calc and
# the file manager, and Android Studio, Cursor, VS Code and the Claude app where they're installed
# (sb-agent's; sb-admin's menu hides the AI apps, so they get no icon there). Each app's icon is
# added once, the first time its menu entry is found: one you remove from the panel stays removed,
# and an app installed later (Chrome at sb-admin's first login, the developer tools at sb-agent's)
# gets its icon at the next login. For sb-agent, it also turns off Clipman's clipboard history.
# Started at every desktop login for every user by /etc/xdg/autostart/sb-panel-launchers.desktop,
# and by sb-firstrun when an account's setup finishes. Safe to rerun by hand:
# /usr/local/lib/sandbox-vm/panel-launchers.sh

set -euo pipefail

# In panel order. Each: a name for the record below, then the file names its menu entry can have,
# most likely first
APPS=(
    "firefox firefox_firefox.desktop firefox.desktop"
    "chrome google-chrome.desktop com.google.Chrome.desktop"
    "terminal xfce4-terminal.desktop"
    "mousepad org.xfce.mousepad.desktop mousepad.desktop"
    "calculator mate-calc.desktop org.gnome.Calculator.desktop galculator.desktop"
    "libreoffice-calc libreoffice-calc.desktop"
    "files thunar.desktop"
    "android-studio android-studio.desktop"
    "cursor cursor.desktop"
    "vscode code.desktop"
    "claude com.anthropic.Claude.desktop"
)
# What this has added to the panel ("NAME PLUGIN-ID" lines), so nothing is added twice
RECORD="$HOME/.config/sandbox-vm/panel-launchers"
PANEL_DIR="$HOME/.config/xfce4/panel"

# xfconf-query talks to the desktop session's settings daemon over its D-Bus session bus
if [ -z "${DISPLAY:-}" ] || ! command -v xfconf-query >/dev/null; then
    echo "Error: run this in a terminal on the VM's Xfce desktop (no desktop session found)."
    exit 1
fi

panel_conf() { xfconf-query -c xfce4-panel "$@"; }

# Clipman doesn't start by default, but it's in the menu, and it would keep a history of what's
# copied, which can come from the host's clipboard. Its settings are in the panel's channel. Not for
# sb-admin: sb-agent can't read sb-admin's home, so that history stays out of an agent's reach.
clipman_history_off() {
    [ "$(id -un)" = sb-agent ] || return 0
    panel_conf -p /plugins/clipman/tweaks/inhibit -n -t bool -s true
    panel_conf -p /plugins/clipman/settings/save-on-quit -n -t bool -s false
}

# The numbers in array property $1, one per line
int_array() {
    panel_conf -p "$1" 2>/dev/null | grep -E '^[0-9]+$' || true
}

# Prints this account's menu entry $1, looked up the way the menu does (its own entries first), or
# fails if there's none or it's hidden (Hidden=true: dev-tools-system.sh hides the AI apps from
# sb-admin's menu that way)
find_entry() {
    local dir IFS=:
    for dir in "${XDG_DATA_HOME:-$HOME/.local/share}" ${XDG_DATA_DIRS:-/usr/local/share:/usr/share} \
            /var/lib/snapd/desktop; do
        if [ -f "$dir/applications/$1" ]; then
            ! grep -qx 'Hidden=true' "$dir/applications/$1" || return 1
            printf '%s\n' "$dir/applications/$1"
            return 0
        fi
    done
    return 1
}

# The next unused plugin id (the panel keeps a launcher's files in launcher-ID/, which can outlive it)
next_id() {
    local top
    top="$( { panel_conf -l | sed -n 's|^/plugins/plugin-\([0-9][0-9]*\).*|\1|p'
              find "$PANEL_DIR" -mindepth 1 -maxdepth 1 -name 'launcher-*' -printf '%f\n' 2>/dev/null |
                  sed -n 's/^launcher-\([0-9][0-9]*\)$/\1/p'; } |
            sort -n | tail -n 1)"
    echo $(( ${top:-0} + 1 ))
}

# Prints where plugin $1 is in IDS, or fails if it isn't on the panel
index_of() {
    local i
    for i in "${!IDS[@]}"; do
        if [ "${IDS[$i]}" = "$1" ]; then echo "$i"; return 0; fi
    done
    return 1
}

# Puts plugin $1 in IDS right after plugin $2 (or at BASE when $2 is empty or gone)
insert_after() {
    local pos="$BASE" i
    if [ -n "$2" ] && i="$(index_of "$2")"; then pos=$((i + 1)); fi
    IDS=("${IDS[@]:0:$pos}" "$1" "${IDS[@]:$pos}")
}

# The panel writes its default layout to xfconf when it first starts, at the account's first login
for _ in $(seq 60); do
    panel_conf -p /panels >/dev/null 2>&1 && break
    sleep 1
done
panel="$(int_array /panels | head -n 1)"
if [ -z "$panel" ]; then
    echo "Error: the panel has no settings yet (xfconf-query -c xfce4-panel -p /panels). Log in again."
    exit 1
fi
clipman_history_off
ids_property="/panels/panel-$panel/plugin-ids"
mapfile -t IDS < <(int_array "$ids_property")

# The first icon goes after the applications menu, and after the gap that follows it if there is one
BASE=0
for i in "${!IDS[@]}"; do
    case "$(panel_conf -p "/plugins/plugin-${IDS[$i]}" 2>/dev/null)" in
        whiskermenu|applicationsmenu)
            BASE=$((i + 1))
            if [ "$BASE" -lt "${#IDS[@]}" ] &&
                    [ "$(panel_conf -p "/plugins/plugin-${IDS[$BASE]}" 2>/dev/null)" = separator ]; then
                BASE=$((BASE + 1))
            fi
            break ;;
    esac
done

mkdir -p "$(dirname "$RECORD")"
touch "$RECORD"
added=()
# The icon an app's icon goes after: the last one before it in APPS that's on the panel
previous=""
for app in "${APPS[@]}"; do
    read -r name files <<< "$app"
    id="$(awk -v name="$name" '$1 == name { print $2; exit }' "$RECORD")"
    if [ -n "$id" ]; then
        if index_of "$id" >/dev/null; then previous="$id"; fi
        continue
    fi
    entry=""
    for file in $files; do
        if entry="$(find_entry "$file")"; then break; fi
    done
    [ -n "$entry" ] || continue

    id="$(next_id)"
    mkdir -p "$PANEL_DIR/launcher-$id"
    cp "$entry" "$PANEL_DIR/launcher-$id/$name.desktop"
    panel_conf -p "/plugins/plugin-$id" -n -t string -s launcher
    panel_conf -p "/plugins/plugin-$id/items" -n -a -t string -s "$name.desktop"
    insert_after "$id" "$previous"
    echo "$name $id" >> "$RECORD"
    previous="$id"
    added+=("$name")
done

if [ "${#added[@]}" -eq 0 ]; then
    echo "No new panel icons for $(id -un)."
    exit 0
fi
# A gap between the icons and the window buttons, added with the first icons
if ! grep -q '^separator ' "$RECORD"; then
    id="$(next_id)"
    panel_conf -p "/plugins/plugin-$id" -n -t string -s separator
    panel_conf -p "/plugins/plugin-$id/style" -n -t uint -s 0
    insert_after "$id" "$previous"
    echo "separator $id" >> "$RECORD"
fi

args=()
for id in "${IDS[@]}"; do args+=(-t int -s "$id"); done
panel_conf -p "$ids_property" -a "${args[@]}"
# The panel only loads new plugins when it starts
if pgrep -u "$(id -u)" -x xfce4-panel >/dev/null; then
    xfce4-panel -r
fi
echo "Added panel icons for $(id -un): ${added[*]}"
