#!/bin/bash
# Tests which SSH keys sandbox-git offers to the VM (setup_ssh in host/sandbox-git/vm-ssh.sh), with
# the real ssh, a throwaway sshd on this machine and a throwaway ssh-agent holding keys of each kind.

# sandbox-git, which ShellCheck doesn't follow here, sets SSH_OPTS and SANDBOX_KEY; the EXIT trap
# calls stop_test_servers
# shellcheck disable=SC2154,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

SSHD="$(command -v sshd || echo /usr/sbin/sshd)"
for tool in "$SSHD" ssh ssh-agent ssh-add ssh-keygen python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "skipped: $tool isn't installed"
        exit 77
    fi
done

export HOME="$T/home"
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

# shellcheck source=/dev/null
. "$REPO_DIR/sandbox-git"
# sandbox-git sets these, and this test checks failures itself
set +e +o pipefail

# Not called cleanup: sandbox-git has one
SSHD_PID=""; AGENT_PID=""
stop_test_servers() {
    [ -z "$SSHD_PID" ] || kill "$SSHD_PID" 2>/dev/null
    [ -z "$AGENT_PID" ] || kill "$AGENT_PID" 2>/dev/null
    rm -rf "$T"
}
trap stop_test_servers EXIT

new_key() { ssh-keygen -q -t ed25519 -N '' -f "$1"; }
fingerprint() { ssh-keygen -lf "$1" | awk '{print $2}'; }

# On disk: an ordinary key, and the public half of a key only the agent holds (a hardware token or a
# password manager's agent looks like that). In the agent only: a key for something else entirely.
new_key "$HOME/.ssh/id_ed25519"
new_key "$HOME/.ssh/id_token"
new_key "$T/work_key"
ID_KEY="$(fingerprint "$HOME/.ssh/id_ed25519.pub")"
TOKEN_KEY="$(fingerprint "$HOME/.ssh/id_token.pub")"
WORK_KEY="$(fingerprint "$T/work_key.pub")"

export SSH_AUTH_SOCK="$T/a"
eval "$(ssh-agent -a "$SSH_AUTH_SOCK" -s)" >/dev/null
AGENT_PID="${SSH_AGENT_PID:-}"
ssh-add -q "$T/work_key" "$HOME/.ssh/id_token" 2>/dev/null
rm -f "$HOME/.ssh/id_token"

PORT="$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
ssh-keygen -q -t ed25519 -N '' -f "$T/host_key"
: >"$T/authorized_keys"
chmod 600 "$T/authorized_keys"
cat >"$T/sshd_config" <<CONF
ListenAddress 127.0.0.1
Port $PORT
HostKey $T/host_key
PidFile $T/sshd.pid
AuthorizedKeysFile $T/authorized_keys
StrictModes no
UsePAM no
PasswordAuthentication no
LogLevel ERROR
CONF
"$SSHD" -D -e -f "$T/sshd_config" 2>"$T/sshd.log" &
SSHD_PID=$!
up=false
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
        up=true
        break
    fi
    sleep 0.25
done
if [ "$up" = false ]; then
    echo "skipped: a throwaway sshd wouldn't start: $(head -n 1 "$T/sshd.log")"
    exit 77
fi

# try: logs in with what setup_ssh chose. -F: not your own ~/.ssh/config. Sets LOG and LOGIN_RC.
try() {
    setup_ssh
    LOG="$(ssh -F /dev/null "${SSH_OPTS[@]}" -v -T -p "$PORT" \
        -o UserKnownHostsFile="$T/known_hosts" -o GlobalKnownHostsFile=/dev/null \
        "$(id -un)@127.0.0.1" true 2>&1)"
    LOGIN_RC=$?
}

pass() { echo "pass: $1"; }
offered() { printf '%s\n' "$LOG" | grep -F "Offering public key" | grep -qF "$1"; }

# With nothing authorized, ssh offers every key it's willing to
try
if offered "$ID_KEY"; then pass "an id_* key is offered"; else bad "an id_* key isn't offered"; fi
if offered "$TOKEN_KEY"; then pass "an id_* key only the agent holds is offered"; else bad "an id_* key only the agent holds isn't offered"; fi
if offered "$WORK_KEY"; then bad "the agent's other key is offered to the VM"; else pass "the agent's other key isn't offered"; fi

new_key "$SANDBOX_KEY"
SANDBOX_FP="$(fingerprint "$SANDBOX_KEY.pub")"
try
if offered "$SANDBOX_FP"; then pass "the sandbox key is offered"; else bad "the sandbox key isn't offered"; fi
if offered "$WORK_KEY"; then
    bad "the agent's other key is offered, with the sandbox key there"
else
    pass "the agent's other key isn't offered, with the sandbox key there"
fi
rm -f "$SANDBOX_KEY" "$SANDBOX_KEY.pub"

# A real login with the key only the agent holds
cat "$HOME/.ssh/id_token.pub" >"$T/authorized_keys"
try
if [ "$LOGIN_RC" -eq 0 ]; then
    pass "a login works with an id_* key only the agent holds"
else
    bad "no login with an id_* key only the agent holds: $(printf '%s\n' "$LOG" | tail -n 2)"
fi

exit "$FAILED"
