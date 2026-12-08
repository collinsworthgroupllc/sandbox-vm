# shellcheck shell=bash
# The scanners fetch runs (gitleaks, semgrep, osv-scanner, shellcheck), and big files.
# Part of sandbox-git, which sources it.

# save_clean FILE: makes a saved report as safe to show as the screen is (clean.py strip-color). The
# scanners quote the VM's files, and their control characters would act on a terminal that shows
# the raw report (cat). If it can't, the report says so, rather than keep raw text.
save_clean() {
    if clean strip-color <"$1" >"$1.clean" 2>/dev/null; then
        mv -f "$1.clean" "$1"
    else
        rm -f "$1.clean"
        echo "sandbox-git couldn't make this report safe to show, so it was left out. Run fetch again." >"$1"
    fi
}

# Runs a scanner in the temp folder (never in your repo), output to $WORK/NAME.txt, cleaned; sets
# SCAN_RC. GIT_CEILING_DIRECTORIES stops a scanner's git calls from finding any repo around the copy.
run_scanner() {
    local name="$1"; shift
    SCAN_RC=0
    (cd "$WORK" && GIT_CEILING_DIRECTORIES="$WORK" NO_COLOR=1 TERM=dumb "$@") \
        >"$WORK/$name.txt" 2>&1 </dev/null || SCAN_RC=$?
    save_clean "$WORK/$name.txt"
}

# Runs shellcheck in the temp folder on the files listed in $1 (NUL-separated, relative to $WORK),
# 100 at a time so the command line can't get too long, output to $WORK/shellcheck.txt; sets
# SCAN_RC: 0 nothing found, 1 found something, other: a batch couldn't finish.
run_shellcheck() {
    local f files=()
    SCAN_RC=0
    : >"$WORK/shellcheck.txt"
    while IFS= read -r -d '' f; do
        files+=("$f")
        if [ "${#files[@]}" -ge 100 ]; then
            shellcheck_batch "${files[@]}"
            files=()
        fi
    done <"$1"
    if [ "${#files[@]}" -gt 0 ]; then
        shellcheck_batch "${files[@]}"
    fi
    save_clean "$WORK/shellcheck.txt"
}

# --norc: the VM's .shellcheckrc can't turn checks off (it's left out of the copy too). No -x, so
# source statements and "# shellcheck source=" comments aren't followed to other files.
shellcheck_batch() {
    local rc=0
    (cd "$WORK" && NO_COLOR=1 TERM=dumb shellcheck --norc --format=gcc -- "$@") \
        >>"$WORK/shellcheck.txt" 2>&1 </dev/null || rc=$?
    if [ "$rc" -gt 1 ]; then
        SCAN_RC="$rc"
    elif [ "$rc" -eq 1 ] && [ "$SCAN_RC" -eq 0 ]; then
        SCAN_RC=1
    fi
}

# A scanner installed as a snap can't read the temp folder in /tmp (each snap has its own) or in a
# hidden folder in your home. Says so when $1 is one and the temp folder is there.
snap_note() {
    local path
    path="$(command -v "$1" 2>/dev/null)" || return 0
    case "$path" in /snap/*) ;; *) return 0 ;; esac
    case "$WORK" in "${HOME%/}"/[!.]*) return 0 ;; esac
    note "$1 is a snap ($path), and snaps can't read files in /tmp or in hidden folders in your home. Install it another way (see docs/vulnerability-scanning.md), or give fetch a temp folder in your home: mkdir -p ~/sandbox-git-tmp && TMPDIR=~/sandbox-git-tmp sandbox-git fetch"
}

# Reports one scanner's result. $2: what the exit status meant (clean, findings, nothing, error);
# for nothing, $3 says what there was nothing of; for findings, $3 is the part of the report to show
# (by default all of it).
scan_result() {
    local name="$1" verdict="$2" lines shown
    case "$verdict" in
      clean)   ok "$name: nothing found." ;;
      nothing) ok "$name: $3" ;;
      findings)
        ATTENTION=true
        shown="${3:-$WORK/$name.txt}"
        warn "$name found something (full report: $WORK/$name.txt):"
        clean strip-color <"$shown" | head -n "$SCAN_LINES" | indent
        lines="$(wc -l <"$shown" | tr -d ' ')"
        [ "$lines" -le "$SCAN_LINES" ] || note "... $((lines - SCAN_LINES)) more lines in ${shown##*/}"
        ;;
      error)
        ATTENTION=true
        warn "$name couldn't finish (exit status $SCAN_RC), so it didn't check this code. Its last lines ($WORK/$name.txt):"
        clean strip-color <"$WORK/$name.txt" | tail -n 15 | indent
        snap_note "$name"
        ;;
    esac
}

# numbers N TEXT: true if TEXT is N whole numbers, a space between each (scan-summary.py's counts)
numbers() {
    local count=0
    case "$2" in *[!0-9\ ]*) return 1 ;; esac
    for _ in $2; do count=$((count + 1)); done
    [ "$count" -eq "$1" ]
}

# Major, minor and patch version of a tool from its version output, e.g. "8 21 2" (patch 0 if it
# has none); empty if it has no version. Never fails: a tool whose version command errors would
# otherwise stop the run (set -e).
version_of() {
    "$@" 2>/dev/null \
        | sed -n 's/^[^0-9]*\([0-9][0-9]*\)\.\([0-9][0-9]*\)\(\.\([0-9][0-9]*\)\)\{0,1\}.*/\1 \2 \4/p' \
        | head -n 1 | awk 'NF { print $1, $2, ($3 == "" ? 0 : $3) }' || true
}

# big_files DIR BYTES: prints every file under DIR bigger than BYTES (as paths in the repo: without
# DIR's tree/ or collision-N/ folder; cleaned for the terminal), one per line. A line break in a
# name is written as \n or \r, so it can't start a line of its own, and a byte that isn't UTF-8 as
# ?, so it can't stop the run in a strict UTF-8 locale.
big_files() {
    python3 -I -c '
import os, sys
top, limit = sys.argv[1], int(sys.argv[2])
found = []
for root, dirs, files in os.walk(top):
    dirs.sort()
    for name in sorted(files):
        path = os.path.join(root, name)
        if os.path.isfile(path) and not os.path.islink(path) and os.path.getsize(path) > limit:
            rel = os.path.relpath(path, top).split(os.sep, 1)
            rel = rel[1] if len(rel) == 2 and (rel[0] == "tree" or rel[0].startswith("collision-")) else os.sep.join(rel)
            rel = rel.replace("\n", "\\n").replace("\r", "\\r")
            found.append("%s (%d MB)" % (rel, os.path.getsize(path) // 1000000))
sys.stdout.buffer.write("".join(line + "\n" for line in found).encode("utf-8", "replace"))
' "$1" "$2" | clean
}

# gitleaks_dir, gitleaks_detect NAME DIR OPTION...: run gitleaks on DIR as the scanner NAME, the way
# gitleaks 8.19 and later does it and the way older ones do.
gitleaks_dir() {
    local name="$1" dir="$2"; shift 2
    run_scanner "$name" gitleaks dir "$@" "$dir"
}
gitleaks_detect() {
    local name="$1" dir="$2"; shift 2
    run_scanner "$name" gitleaks detect --no-git "$@" --source "$dir"
}

# rescan_renamed DIR LEFT_OUT RUN OPTION...: scans DIR and LEFT_OUT again with gitleaks (RUN is one
# of the two above), with every file under a number: gitleaks skips some files by name, and LEFT_OUT
# holds the ignore and scanner-settings files export.py keeps out of DIR. Text files get a blank
# first line, as gitleaks also skips some by their first bytes. Its report is what the first scan
# didn't find, with the real paths and lines back on; renamed.py has the details. The copies are
# made under the file size limit, and cleanup removes them and the links.
rescan_renamed() {
    local dir="$1" left_out="$2" run="$3" name=gitleaks-renamed helper="$SANDBOX_GIT_LIB/renamed.py" rc
    shift 3
    if ! (limit_file_size
          python3 -I "$helper" link "$WORK/renamed" "$WORK/renamed.names" "$dir" "$left_out") \
            >"$WORK/$name.txt" 2>&1; then
        save_clean "$WORK/$name.txt"
        SCAN_RC=1
        scan_result "$name" error
        return 0
    fi
    "$run" "$name" "$WORK/renamed" "$@" --report-path "$WORK/$name.json"
    case "$SCAN_RC" in
      0) scan_result "$name" clean ;;
      1)
        rc=0
        python3 -I "$helper" report "$WORK/renamed.names" "$WORK/gitleaks.json" \
            "$WORK/$name.json" >"$WORK/$name.txt" 2>&1 || rc=$?
        save_clean "$WORK/$name.txt"
        if [ "$rc" -ne 0 ]; then
            scan_result "$name" error
        elif [ -s "$WORK/$name.txt" ]; then
            scan_result "$name" findings
        else
            scan_result "$name" nothing "nothing the first scan didn't find."
        fi
        ;;
      *) scan_result "$name" error ;;
    esac
}

# scan_gitleaks DIR LEFT_OUT: looks for secrets in DIR, and in the files of LEFT_OUT, with gitleaks. --redact keeps secrets off the screen;
# --verbose prints each finding (without it gitleaks only says how many it found).
# --ignore-gitleaks-allow (8.18.1 and later): the VM's gitleaks:allow comments don't hide secrets.
# --config: your settings (SANDBOX_GIT_GITLEAKS_CONFIG); the VM's are left out. The JSON reports are
# for rescan_renamed.
scan_gitleaks() {
    local dir="$1" left_out="$2" v major minor patch allow flags run options
    v="$(version_of gitleaks version)"
    read -r major minor patch <<EOF
$v
EOF
    allow=""
    flags="$({ gitleaks --help; gitleaks detect --help; } 2>&1 || true)"
    case "$flags" in *--ignore-gitleaks-allow*) allow=--ignore-gitleaks-allow ;; esac
    run=gitleaks_detect
    if [ -n "$v" ] && { [ "$major" -gt 8 ] || { [ "$major" -eq 8 ] && [ "$minor" -ge 19 ]; }; }; then
        run=gitleaks_dir
    fi
    options=(--no-banner --redact --verbose --report-format json ${allow:+"$allow"}
        ${GITLEAKS_SETTINGS:+--config "$GITLEAKS_SETTINGS"})
    "$run" gitleaks "$dir" "${options[@]}" --report-path "$WORK/gitleaks.json"
    case "$SCAN_RC" in 0) scan_result gitleaks clean ;; 1) scan_result gitleaks findings ;; *) scan_result gitleaks error ;; esac
    [ "$SCAN_RC" -gt 1 ] || rescan_renamed "$dir" "$left_out" "$run" "${options[@]}"
    [ -n "$allow" ] ||
        note "This gitleaks still skips lines marked gitleaks:allow (8.18.1 and later can scan them); fetch lists the files that have them. Update it."
}

# scan_semgrep DIR: looks for malicious or unsafe code in DIR, with semgrep.
scan_semgrep() {
    local dir="$1" help report="" listing=--strict nosemignore="" counts="" name
    local found=0 unread=0 failed=0 same_found=0 same_unread=0 same_failed=0
    # Without a .semgrepignore, semgrep skips tests/, vendor/, build/, dist/, node_modules/ and
    # *.min.js, where the agent could put code. An empty one (where semgrep looks: its working
    # folder, and the top of what it scans) makes it scan everything. --x-ignore-semgrepignore-files
    # (newer semgrep) does that too, and also ignores any .semgrepignore in the VM's folders, should
    # one get past export.py under a name it doesn't know.
    printf '# Empty on purpose: semgrep scans every file.\n' >"$WORK/.semgrepignore"
    printf '# Empty on purpose: semgrep scans every file.\n' >"$dir/.semgrepignore"
    # --disable-nosem: the VM's "nosemgrep" comments don't silence anything. --error: exit 1 on
    # findings. --max-target-bytes: semgrep skips bigger files without saying so, so files over
    # that are listed below. --json-output: semgrep skips what it can't parse in a file and still
    # finds nothing, so the files its JSON report has errors for are listed below too. A semgrep
    # without it gets --strict, which stops at the first such file.
    help="$(TERM=dumb semgrep scan --help 2>&1)" || true
    case "$help" in
        *--json-output*) report="$WORK/semgrep.json"; listing="--json-output=$report" ;;
    esac
    case "$help" in *--x-ignore-semgrepignore-files*) nosemignore=--x-ignore-semgrepignore-files ;; esac
    run_scanner semgrep semgrep scan --config "$SEMGREP_CONFIG" --metrics=off --disable-version-check \
        --disable-nosem --no-git-ignore ${nosemignore:+"$nosemignore"} --max-target-bytes "$SEMGREP_MAX_BYTES" \
        --error "$listing" "$dir"
    # From its JSON report: each finding once, the files it couldn't fully read, the rules that
    # failed on a file, and apart from those, what's in files that haven't changed (scan-summary.py).
    # Without the report, or with no finding in it, the text report is shown as it is.
    if [ -n "$report" ] && [ "$SCAN_RC" -le 1 ]; then
        counts="$(python3 -I "$SANDBOX_GIT_LIB/scan-summary.py" semgrep "$report" "$WORK" "$dir" \
            "$WORK/unchanged" 2>"$WORK/semgrep-summary.err")" || counts=""
        numbers 6 "$counts" || counts=""
        for name in semgrep-changed semgrep-unread semgrep-rules-failed semgrep-pro-only unchanged; do
            [ ! -f "$WORK/$name.txt" ] || save_clean "$WORK/$name.txt"
        done
    fi
    if [ -n "$counts" ]; then
        read -r found unread failed same_found same_unread same_failed <<EOF
$counts
EOF
    fi
    case "$SCAN_RC" in
      0) scan_result semgrep clean ;;
      1)
        if [ "$found" -gt 0 ]; then
            scan_result semgrep findings "$WORK/semgrep-changed.txt"
        elif [ "$same_found" -gt 0 ]; then
            ok "semgrep: nothing found in changed files."
        else
            scan_result semgrep findings
        fi
        ;;
      *) scan_result semgrep error ;;
    esac
    [ "$same_found" -eq 0 ] ||
        note "semgrep also found $same_found thing(s) in files that haven't changed $SINCE_LEFT. They're in $WORK/unchanged.txt."
    if [ -z "$report" ]; then
        note "This semgrep can't list the files it couldn't fully read, so it ran with --strict: such a file makes it stop. Update it."
    elif [ "$SCAN_RC" -le 1 ]; then
        if [ -z "$counts" ]; then
            ATTENTION=true
            warn "Couldn't read semgrep's JSON report, so it's unknown which files semgrep fully read: $(tail -n 1 "$WORK/semgrep-summary.err" | clean)"
        fi
        if [ "$unread" -gt 0 ]; then
            ATTENTION=true
            warn "semgrep couldn't fully read these files, so it may have missed code in them. Read them yourself before merging (git show $FETCHED:PATH):"
            show_list "$WORK/semgrep-unread.txt" 20 | indent
        fi
        if [ "$failed" -gt 0 ]; then
            ATTENTION=true
            # Fewer than the unread files: semgrep read these, and its other rules checked them
            warn "Some of semgrep's rules failed on these files, so those rules didn't check them. Its other rules did (git show $FETCHED:PATH):"
            show_list "$WORK/semgrep-rules-failed.txt" 5 | indent
        fi
        [ $((same_unread + same_failed)) -eq 0 ] ||
            note "semgrep couldn't fully check $((same_unread + same_failed)) file(s) that haven't changed $SINCE_LEFT. They're in $WORK/unchanged.txt."
        # Not about the files: semgrep's free engine can't run these rules on any file
        if [ -s "$WORK/semgrep-pro-only.txt" ]; then
            note "These semgrep rules need its Pro engine, which fetch doesn't use, so they can't find anything:"
            show_list "$WORK/semgrep-pro-only.txt" 5 | indent | indent
        fi
    fi
    rm -f "$WORK/semgrep-summary.err"
    for name in semgrep-changed semgrep-unread semgrep-rules-failed semgrep-pro-only; do
        [ -s "$WORK/$name.txt" ] || rm -f "$WORK/$name.txt"
    done
    big_files "$dir" "$SEMGREP_MAX_BYTES" >"$WORK/big-files.txt"
    if [ -s "$WORK/big-files.txt" ]; then
        ATTENTION=true
        warn "semgrep didn't scan these files: they're over $((SEMGREP_MAX_BYTES / 1000000)) MB. Find out what they are before merging (git show $FETCHED:PATH):"
        show_list "$WORK/big-files.txt" 20 | indent
    else
        rm -f "$WORK/big-files.txt"
    fi
}

# scan_osv DIR: looks for dependencies with known vulnerabilities in DIR, with osv-scanner.
scan_osv() {
    local dir="$1" v major minor patch help nocall="" options
    # osv-scanner 2 moved directory scans to "scan source". Exit 128: no lock files found. It's 128
    # too when the ones it found don't parse, and then the output has an error ("Error during
    # extraction"), so that counts as couldn't finish.
    # --no-resolve (1.9.1-1.x: --experimental-no-resolve): don't resolve the dependencies'
    # dependencies, which would fetch from registries and URLs the VM's manifests name (see
    # --help). Before 1.9.1 there's no way to turn it off.
    v="$(version_of osv-scanner --version)"
    read -r major minor patch <<EOF
$v
EOF
    # --no-call-analysis=all: call analysis would run go (govulncheck) in DIR for a Go dependency
    # with a known vulnerability, and Rust's runs build scripts. Without it, Go findings aren't
    # marked as called or not, so every one is shown. 2.x lists it under "scan source --help".
    # (The help is collected first: grep -q under pipefail can fail the pipe; tests/test-pipes.sh.)
    help="$({ osv-scanner scan source --help; osv-scanner --help; } 2>&1)" || true
    case "$help" in
        *--no-call-analysis*) nocall="--no-call-analysis=all" ;;
    esac
    # --config: your settings (SANDBOX_GIT_OSV_CONFIG) or an empty file, so it never reads an
    # osv-scanner.toml in the VM's folders, should one get past export.py under a name it doesn't
    # know. --no-ignore: nor does a .gitignore hide lock files from it.
    : >"$WORK/osv-scanner.toml"
    options=(--recursive --no-ignore ${nocall:+"$nocall"} --config "${OSV_SETTINGS:-$WORK/osv-scanner.toml}")
    if [ -n "$v" ] && [ "$major" -ge 2 ]; then
        run_scanner osv-scanner osv-scanner scan source --no-resolve "${options[@]}" "$dir"
    elif [ -n "$v" ] && [ "$major" -eq 1 ] && { [ "$minor" -ge 10 ] || { [ "$minor" -eq 9 ] && [ "$patch" -ge 1 ]; }; }; then
        run_scanner osv-scanner osv-scanner --experimental-no-resolve "${options[@]}" "$dir"
    else
        run_scanner osv-scanner osv-scanner "${options[@]}" "$dir"
        if [ -n "$v" ]; then v="version ${v// /.}"; else v="its version is unknown"; fi
        note "This osv-scanner ($v) may not take --no-resolve, so it may look up the dependencies of Maven pom.xml files on the internet; update it to 2.x."
    fi
    if [ -z "$nocall" ]; then
        note "This osv-scanner can't turn call analysis off, so for a Go dependency with a known vulnerability it may run go in the scanned copy; update it to 2.x."
    fi
    case "$SCAN_RC" in
      0) scan_result osv-scanner clean ;;
      1) scan_result osv-scanner findings ;;
      128)
        if grep -qi error "$WORK/osv-scanner.txt"; then
            scan_result osv-scanner error
        else
            scan_result osv-scanner nothing "no dependency lock files or manifests to check."
        fi
        ;;
      *) scan_result osv-scanner error ;;
    esac
}

# scan_shellcheck: looks for bugs in the .sh and .bash files export.py listed, with shellcheck. What
# it finds in files that haven't changed is shown apart (scan-summary.py); if they can't be told
# apart, its whole report is shown.
scan_shellcheck() {
    local counts changed=0 same=0
    if [ -s "$WORK/shell-scripts" ]; then
        run_shellcheck "$WORK/shell-scripts"
        case "$SCAN_RC" in
          0) scan_result shellcheck clean ;;
          1)
            if counts="$(python3 -I "$SANDBOX_GIT_LIB/scan-summary.py" shellcheck "$WORK/shellcheck.txt" \
                    "$WORK/shell-scripts" "$WORK/unchanged" "$WORK" 2>/dev/null)" && numbers 2 "$counts"; then
                read -r changed same <<EOF
$counts
EOF
            fi
            [ ! -f "$WORK/unchanged.txt" ] || save_clean "$WORK/unchanged.txt"
            if [ "$changed" -gt 0 ]; then
                scan_result shellcheck findings "$WORK/shellcheck-changed.txt"
            elif [ "$same" -gt 0 ]; then
                ok "shellcheck: nothing found in changed files."
            else
                scan_result shellcheck findings
            fi
            [ "$same" -eq 0 ] ||
                note "shellcheck also found $same thing(s) in files that haven't changed $SINCE_LEFT. They're in $WORK/unchanged.txt."
            [ -s "$WORK/shellcheck-changed.txt" ] || rm -f "$WORK/shellcheck-changed.txt"
            ;;
          *) scan_result shellcheck error ;;
        esac
    else
        scan_result shellcheck nothing "no .sh or .bash files to check."
    fi
}

# run_scanners DIR LEFT_OUT BRANCH: scans DIR with every installed scanner, and LEFT_OUT (export.py's
# ignore and scanner-settings files) with gitleaks' second scan only. None of them runs the code.
# BRANCH is the VM's branch, for what the scanners say about files that haven't changed: those
# export.py lists in $WORK/unchanged, the files the review doesn't count as changed.
run_scanners() {
    local dir="$1" left_out="$2" missing=""
    SINCE_LEFT="since sandbox/$3 left $LOCAL_NAME"
    info "Scanning the copied files (secrets, malicious or unsafe code, vulnerable dependencies, shell script bugs)..."

    if command -v gitleaks >/dev/null 2>&1; then
        scan_gitleaks "$dir" "$left_out"
    else
        missing="$missing gitleaks"
    fi

    if command -v semgrep >/dev/null 2>&1; then
        scan_semgrep "$dir"
    else
        missing="$missing semgrep"
    fi

    if command -v osv-scanner >/dev/null 2>&1; then
        scan_osv "$dir"
    else
        missing="$missing osv-scanner"
    fi

    if command -v shellcheck >/dev/null 2>&1; then
        scan_shellcheck
    else
        missing="$missing shellcheck"
    fi

    # A missing scanner means the commit wasn't fully checked, so fetch exits with 2, as
    # vulnerability-scanning.sh does
    if [ -n "$missing" ]; then
        ATTENTION=true
        if [ "$missing" = " gitleaks semgrep osv-scanner shellcheck" ]; then
            warn "No scanner is installed, so nothing was scanned: review every change yourself before merging."
        else
            warn "Not installed, so not scanned with:$missing."
        fi
        note "To install them:"
        printf '%s\n' "$SCANNERS_INSTALL" | sed 's/^/      /'
    fi
    if [ "$KEEP" != true ]; then
        rm -rf "$WORK/files" "$WORK/left-out"
    fi
}
