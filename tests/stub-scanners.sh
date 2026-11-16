# shellcheck shell=bash
# Stand-ins for the four scanners, for the tests that need to choose what a scanner finds, and the
# flags those tests check. Sourced.

SCANNERS="gitleaks osv-scanner shellcheck semgrep"
# What the stand-ins' --help lists, unless STUB_HELP says otherwise
STUB_HELP_ALL="--ignore-gitleaks-allow --no-resolve --no-call-analysis --x-ignore-semgrepignore-files --json-output"

# stub_scanners DIR LOG: writes the stand-ins to DIR. Each answers the version and --help checks (with
# STUB_VERSION and STUB_HELP, if set), logs every other call to LOG, prints STUB_OUTPUT, runs STUB_RUN, writes
# STUB_REPORT or an empty list to a --report-path, STUB_JSON (with @TARGET@ for the last argument) or
# a report without errors to a --json-output=FILE, and exits with the status rcs set.
stub_scanners() {
    local dir="$1" log="$2" name status
    for name in $SCANNERS; do
        case "$name" in
          gitleaks) status=RC_GITLEAKS ;;
          osv-scanner) status=RC_OSV ;;
          shellcheck) status=RC_SHELLCHECK ;;
          semgrep) status=RC_SEMGREP ;;
        esac
        cat >"$dir/$name" <<STUB
#!/bin/sh
case "\$*" in
  *--help*) echo "\${STUB_HELP-$STUB_HELP_ALL}"; exit 0 ;;
  version|--version) echo "$name version \${STUB_VERSION:-9.0.0}"; exit 0 ;;
esac
echo "$name \$*" >>"$log"
[ -z "\${STUB_OUTPUT:-}" ] || printf '%b\n' "\$STUB_OUTPUT"
[ -z "\${STUB_RUN:-}" ] || sh -c "\$STUB_RUN"
json=""
while [ \$# -gt 0 ]; do
    [ "\$1" != --report-path ] || printf '%s\n' "\${STUB_REPORT:-[]}" >"\$2"
    case "\$1" in --json-output=*) json="\${1#--json-output=}" ;; esac
    last="\$1"
    shift
done
if [ -n "\$json" ]; then
    if [ -n "\${STUB_JSON:-}" ]; then
        printf '%s\n' "\$STUB_JSON" | sed "s|@TARGET@|\$last|g"
    else
        echo '{"results": [], "errors": []}'
    fi >"\$json"
fi
exit \${$status:-0}
STUB
        chmod +x "$dir/$name"
    done
}

# What fetch and vulnerability-scanning.sh must both pass, so that nothing in a repo can silence a
# scanner or have it send anything out: "SCANNER FLAG", a line each, for missing_flags (tests/lib.sh)
SCANNER_FLAGS='gitleaks --ignore-gitleaks-allow
gitleaks --redact
osv-scanner --no-resolve
osv-scanner --no-call-analysis=all
osv-scanner --no-ignore
osv-scanner --config
shellcheck --norc
semgrep --disable-nosem
semgrep --metrics=off
semgrep --x-ignore-semgrepignore-files'

# rcs G O S E: the stand-ins' exit statuses for gitleaks, osv-scanner, shellcheck and semgrep
rcs() {
    RC_GITLEAKS="$1" RC_OSV="$2" RC_SHELLCHECK="$3" RC_SEMGREP="$4"
    export RC_GITLEAKS RC_OSV RC_SHELLCHECK RC_SEMGREP
}
