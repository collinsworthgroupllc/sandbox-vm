# shellcheck shell=bash
# The scanner settings that sandbox-git fetch and vulnerability-scanning.sh share, so both scan
# alike. Both source this file. It only sets variables.

SEMGREP_CONFIG="${SANDBOX_GIT_SEMGREP_CONFIG:-p/default}"   # semgrep's rules (its --config)
SEMGREP_MAX_BYTES=10000000                                  # semgrep skips bigger files (its default: 1 MB)
