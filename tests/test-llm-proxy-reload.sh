#!/bin/bash
# llm-proxy's reload waits for nginx's old workers, which still hold the old keys, so that
# "llm-proxy test" run right after set-key gets the new keys. In a test VM it didn't: the test answered
# with the old key, as systemctl reload returns once nginx is signalled. An old worker still there
# after the wait means nginx didn't load the new config, and the reload fails.
#
# Also: change_key puts the old key file back when the reload fails and the proxy still runs (with
# the proxy down, the change stays, so a removed key can't come back), set-key refuses a key on the
# command line, llm-proxy test tells the proxy's own 503 from a provider's, and after-update
# restarts the proxy only when an update replaced a file it runs.
#
# llm-proxy belongs in the VM, so this copies out only those functions and runs them with systemctl,
# pgrep, kill, curl and sleep replaced by shell functions. Nothing is started or signalled.

# The copied-out function, which ShellCheck doesn't follow, calls these and reads these variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

fn="$(sed -n '/^reload_proxy() {$/,/^}$/p' "$REPO_DIR/vm/llm-proxy")"
[ -n "$fn" ] || { bad "vm/llm-proxy has no reload_proxy"; exit 1; }
eval "$fn"

SERVICE=sb-llm-proxy.service
die() { echo "die: $*"; exit 3; }
systemd_running() { true; }
systemctl() {
    case "$1" in
        show) echo 100 ;;
        try-reload-or-restart) echo reload >>"$T/calls" ;;
    esac
}
pgrep() { [ "$*" = "-P 100" ] && printf '101\n102\n'; }
# The old workers go after LIVES more checks each, or never with LIVES=forever
kill() {
    local n
    [ "$1" = -0 ] || return 1
    [ "$LIVES" != forever ] || return 0
    n="$(cat "$T/checks.$2" 2>/dev/null || echo 0)"
    echo $((n + 1)) >"$T/checks.$2"
    [ "$n" -lt "$LIVES" ]
}
sleep() { echo "sleep $1" >>"$T/calls"; }

: >"$T/calls"
LIVES=3 reload_proxy
[ "$(head -n 1 "$T/calls")" = reload ] || bad "it didn't reload first: $(cat "$T/calls")"
[ "$(grep -c '^sleep' "$T/calls")" -eq 6 ] || bad "it didn't wait for the old workers: $(cat "$T/calls")"
[ "$(cat "$T/checks.101")" = 5 ] && [ "$(cat "$T/checks.102")" = 5 ] ||
    bad "it didn't check each old worker until it was gone, and once more after"

# A worker that never goes: it gives up in all, not per worker. That's a little after nginx closes
# an old worker's streams (worker_shutdown_timeout), so remove-key returns once no request uses the
# old key. A worker still there then means nginx didn't load the new config: that's an error.
limit="$(sed -n 's/^worker_shutdown_timeout \([0-9][0-9]*\)s;$/\1/p' "$REPO_DIR/vm/llm-proxy.conf")"
[ -n "$limit" ] || { bad "llm-proxy.conf has no worker_shutdown_timeout in seconds"; limit=0; }
: >"$T/calls"
out="$(LIVES=forever reload_proxy)"
case "$out" in *"die: the proxy didn't load the new keys"*) ;; *) bad "a worker that never goes isn't an error: $out" ;; esac
waits="$(grep -c '^sleep 0.1$' "$T/calls")"
[ "$waits" -gt $((limit * 10)) ] && [ "$waits" -le $((limit * 10 + 30)) ] ||
    bad "it didn't give up a little after $limit seconds: $waits waits of 0.1 s"

# No proxy running yet: nothing to wait for
systemctl() { case "$1" in show) echo 0 ;; try-reload-or-restart) echo reload >>"$T/calls" ;; esac; }
: >"$T/calls"
LIVES=forever reload_proxy
[ "$(cat "$T/calls")" = reload ] || bad "it waited with no proxy running: $(cat "$T/calls")"

# --- Changing a key: the old file comes back if the proxy doesn't load the new one ---
for name in key_line write_key change_key lock_keys remove_stale_key_files no_key_argument test_provider after_update \
        has_key remove_key; do
    fn="$(sed -n "/^$name() {\$/,/^}\$/p" "$REPO_DIR/vm/llm-proxy")"
    [ -n "$fn" ] || { bad "vm/llm-proxy has no $name"; continue; }
    eval "$fn"
done
KEY_DIR="$T/keys" ACCOUNT=sb-llm-proxy
mkdir "$KEY_DIR"
chown() { :; }
# macOS has no flock: a stand-in that takes the lock, or with FLOCK_RC=1 gives up as when another run
# holds it
flock() { [ "$1 $2" = "-w 30" ] || return 2; return "${FLOCK_RC:-0}"; }
key_line OLD >"$KEY_DIR/anthropic.conf"
reload_proxy() { die "the proxy didn't reload"; }
out="$(change_key anthropic NEW)"
case "$out" in *"die: nothing changed: the proxy keeps the key it had"*) ;; *) bad "a failed reload wasn't reported: $out" ;; esac
[ "$(cat "$KEY_DIR/anthropic.conf")" = "$(key_line OLD)" ] || bad "a failed reload left the new key in the file"
# With no key file before, a failed reload leaves one with no key, and says so rather than "that key again"
rm "$KEY_DIR/anthropic.conf"
out="$(change_key anthropic NEW)"
case "$out" in *"was missing; it now holds no key"*) ;; *) bad "a failed reload with no key file before said: $out" ;; esac
[ "$(cat "$KEY_DIR/anthropic.conf")" = "$(key_line "")" ] || bad "a failed reload with no key file before left: $(cat "$KEY_DIR/anthropic.conf")"
key_line OLD >"$KEY_DIR/anthropic.conf"
# The proxy down after a failed reload: said so, not "it keeps the key it had"
systemctl() { [ "$1" != is-active ]; }
out="$(change_key anthropic NEW)"
case "$out" in *"die: the proxy isn't running"*) ;; *) bad "a failed reload with the proxy down said: $out" ;; esac
# Then a removed key stays out of the file: the proxy doesn't get it back when it starts
key_line OLD >"$KEY_DIR/anthropic.conf"
out="$(change_key anthropic "")"
[ "$(cat "$KEY_DIR/anthropic.conf")" = "$(key_line "")" ] || bad "a removed key came back into the file with the proxy down"
case "$out" in *"holds the change"*"Revoke the old anthropic key"*) ;; *) bad "remove-key with the proxy down said: $out" ;; esac
# A change with the proxy stopped (try-reload-or-restart leaves it so) says when it takes effect
reload_proxy() { :; }
out="$(change_key anthropic NEW)"
case "$out" in *"The proxy isn't running: it reads this when it starts"*) ;; *) bad "a change with the proxy stopped said: $out" ;; esac
reload_proxy() { die "the proxy didn't reload"; }
systemctl() { true; }   # from here, the proxy runs
# A backup a cut-off run left, which holds a key, goes at the next change
: >"$KEY_DIR/.anthropic.old.left"
reload_proxy() { :; }
(change_key anthropic NEW) || bad "a key change failed"
[ ! -e "$KEY_DIR/.anthropic.old.left" ] || bad "a key change kept a backup an earlier run left"
[ "$(cat "$KEY_DIR/anthropic.conf")" = "$(key_line NEW)" ] || bad "a key change didn't save the key"
[ "$(find "$KEY_DIR" -name '.*' | wc -l)" -eq 0 ] || bad "a key change left files behind: $(ls -a "$KEY_DIR")"
# Another run's backup stays while that run holds the lock; this run waits for it, then gives up
: >"$KEY_DIR/.anthropic.old.other"
out="$(FLOCK_RC=1 change_key anthropic NEW)"
case "$out" in *"die: another set-key"*) ;; *) bad "a key change didn't wait for another run: $out" ;; esac
[ -e "$KEY_DIR/.anthropic.old.other" ] || bad "a key change removed the backup of a run that still holds the lock"
rm -f "$KEY_DIR/.anthropic.old.other"
# remove-key with no key in the file still reloads, so the proxy drops a key the file lost, and
# leftover key files go; it says there was none in the file
require_root() { :; }
known_provider() { :; }
key_line "" >"$KEY_DIR/openai.conf"
: >"$KEY_DIR/.openai.old.left"
reload_proxy() { echo reloaded; }
out="$(remove_key openai)"
[ "$out" = "reloaded"$'\n'"There was no openai key in its file. The proxy now has none. If you set one before, revoke it at openai too." ] ||
    bad "remove-key with no key in the file said: $out"
[ ! -e "$KEY_DIR/.openai.old.left" ] || bad "remove-key with no key in the file left a key backup"
# A key typed on the command line is refused, and named as exposed
case "$(no_key_argument anthropic sk-ant-123)" in *"don't put the key on the command line"*) ;; *) bad "a key on the command line wasn't refused" ;; esac
(no_key_argument anthropic) || bad "set-key with no key on the command line was refused"

# --- llm-proxy test: the proxy's own 503 means no key; a provider's means it's unavailable ---
ADDRESS=http://127.0.0.1:4141
curl() {
    local out=""
    while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; *) shift ;; esac; done
    printf '%s' "$BODY" >"$out"; printf '%s' "${CODE:-503}"
}
BODY='{"error":"The LLM proxy has no anthropic key. As sb-admin: sudo llm-proxy set-key anthropic"}'
out="$(test_provider anthropic)"; rc=$?
[ "$rc" -eq 3 ] && [[ "$out" == *"no key set"* ]] || bad "the proxy's own 503 isn't 'no key set': $rc $out"
BODY='{"error":"overloaded"}'
out="$(test_provider anthropic)"; rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"unavailable"* ]] || bad "a provider's 503 is read as 'no key set': $rc $out"
# A refused key may only lack the right to list models, which the test asks for
out="$(CODE=401 test_provider openai)"; rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"refused the key (401)"*"may not list models"* ]] || bad "a 401 didn't say the key may not list models: $rc $out"
# Only OpenAI has that permission
for provider in anthropic xai; do
    out="$(CODE=403 test_provider "$provider")"; rc=$?
    [ "$rc" -eq 1 ] && [[ "$out" == *"refused the key (403): it's wrong or revoked" ]] || bad "$provider's 403 isn't 'refused the key': $rc $out"
    [[ "$out" != *"list models"* ]] || bad "$provider's refused key was said to maybe lack a models permission: $out"
done
# A Gemini key can have restrictions, and a new one can take a minute to work
for code in 401 403; do
    out="$(CODE=$code test_provider gemini)"; rc=$?
    [ "$rc" -eq 1 ] && [[ "$out" == *"refused the key ($code)"*"restrictions"*"a minute"* ]] || bad "gemini's $code doesn't name the key's restrictions and the wait: $rc $out"
done
# Google and xAI answer a wrong key with 400, saying so in the body; another 400 stays unexpected
BODY='{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}'
out="$(CODE=400 test_provider gemini)"; rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"refused the key (400)"* ]] || bad "Google's 400 for a wrong key isn't 'refused the key': $rc $out"
BODY='{"code":"Client specified an invalid argument","error":"Incorrect API key provided: xa***00."}'
out="$(CODE=400 test_provider xai)"; rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"refused the key (400)"* ]] || bad "xAI's 400 for a wrong key isn't 'refused the key': $rc $out"
BODY='{"error":"bad request"}'
out="$(CODE=400 test_provider xai)"; rc=$?
[ "$rc" -eq 1 ] && [[ "$out" == *"unexpected answer"* ]] || bad "another 400 was called a refused key: $rc $out"

# --- after-update restarts the proxy only when an update replaced a file it runs ---
# /proc/MAINPID/maps stands in as a file in $T: a replaced file shows there as "(deleted)"
systemctl() {
    case "$1" in
      is-active) true ;;
      show) echo 4242 ;;
      try-restart) echo restart >>"$T/calls" ;;
    esac
}
eval "$(declare -f after_update | sed "s|/proc/|$T/proc/|g")"
mkdir -p "$T/proc/4242"
maps() { printf '%s\n' "$@" >"$T/proc/4242/maps"; }
for case in "none" "nginx /usr/sbin/nginx (deleted)" "libssl.so.3 /usr/lib/x86_64-linux-gnu/libssl.so.3 (deleted)" \
        "none /memfd:x (deleted)" "none /tmp/scratch (deleted)"; do
    want="${case%% *}" line="${case#* }"
    [ "$want" != none ] || [ "$line" != none ] || line=""
    maps "55d0 r-xp 0 fd:01 1 /usr/sbin/nginx" "7f00 r-xp 0 fd:01 2 /usr/lib/x86_64-linux-gnu/libc.so.6" ${line:+"55e0 r-xp 0 fd:01 3 $line"}
    : >"$T/calls"
    out="$(after_update)"
    if [ "$want" = none ]; then
        [ ! -s "$T/calls" ] || bad "after-update restarted the proxy for '$line'"
    else
        [ "$(cat "$T/calls")" = restart ] && [[ "$out" == *"replaced $want"* ]] ||
            bad "after-update didn't restart the proxy when an update replaced $want: $out"
    fi
done

exit "$FAILED"
