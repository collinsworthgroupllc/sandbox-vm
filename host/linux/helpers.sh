# shellcheck shell=bash
# Small helpers: problems for the checks, the sudo hint, sizes, printing commands, free space.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# Adds a "problem - what to do" line to common.sh's PROBLEMS (an array it lists before it stops).
linux_problem() {
    PROBLEMS+=("$1")
}

# How to get sudo, for the messages about it
linux_sudo_hint() {
    echo "ask an administrator to add you to the sudo group (sudo usermod -aG sudo $(id -un)), then log out and back in"
}

# A problem found while measuring the host: it stops a real run, but --help only warns, so it can
# still show the options and limits.
linux_fact_problem() {
    if [ "${SHOW_HELP:-false}" = true ]; then warn "$1"; else die "$1"; fi
}


# Appends ", $2" (or just $2) to the variable named $1.
linux_append() {
    local current="${!1:-}"
    printf -v "$1" '%s' "$current${current:+, }$2"
}

# Prints a command one option per line, ending each line but the last with " \".
linux_print_command() {
    local line="      $1" arg
    shift
    for arg in "$@"; do
        case "$arg" in
          --*) printf '%s \\\n' "$line"; line="          $arg" ;;
          *)   line="$line $(shell_quote "$arg")" ;;
        esac
    done
    printf '%s\n' "$line"
}

# The nearest directory of $1 that exists (itself if it does).
linux_existing_parent() {
    local dir="$1"
    while [ ! -d "$dir" ]; do dir="$(dirname "$dir")"; done
    echo "$dir"
}

# "<free bytes> <filesystem id>" of the directory $1. Free = what a non-root writer may use.
linux_free_and_dev() {
    python3 -I -c 'import os, sys; s = os.statvfs(sys.argv[1]); print(s.f_bavail * s.f_frsize, os.stat(sys.argv[1]).st_dev)' "$1"
}

# The filesystem id of each path given (of its nearest existing parent if it doesn't exist or
# can't be looked at), one per line.
LINUX_PY_DEVS='
import os, sys
for path in sys.argv[1:]:
    while True:
        try:
            print(os.stat(path).st_dev)
            break
        except OSError:
            parent = os.path.dirname(path)
            if parent == path:
                print("-")
                break
            path = parent
'
