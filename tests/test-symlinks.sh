#!/bin/bash
# setup.sh and sandbox-git find their parts in the repo when run through a symlink (a link in
# ~/bin, say), including a relative link and a link to a link. setup.sh gets an unknown option,
# which it refuses before it looks at anything on this host.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
mkdir -p "$T/bin" "$T/other"
for tool in setup.sh sandbox-git; do
    ln -s "$REPO_DIR/$tool" "$T/other/$tool"
    ln -s "../other/$tool" "$T/bin/$tool"
done

out="$("$T/bin/setup.sh" --no-such-option 2>&1)"
case "$out" in
  *"Unknown option '--no-such-option'"*) ;;
  *) bad "setup.sh through a symlink didn't find its parts: $out" ;;
esac
out="$("$T/bin/sandbox-git" --help 2>&1)"
case "$out" in
  *"Usage: sandbox-git"*) ;;
  *) bad "sandbox-git through a symlink didn't find its parts: $(head -n 3 <<<"$out")" ;;
esac

# Read from stdin, setup.sh can't tell where the repo is: it stops, and never runs a host/common.sh
# from the folder it's run in
mkdir -p "$T/elsewhere/host"
echo 'echo SOURCED-FROM-HERE' >"$T/elsewhere/host/common.sh"
out="$(cd "$T/elsewhere" && "$BASH" -s -- --no-such-option <"$REPO_DIR/setup.sh" 2>&1)"
case "$out" in
  *SOURCED-FROM-HERE*) bad "setup.sh from stdin ran host/common.sh from the folder it was run in" ;;
  *"Run setup.sh from the repo by its path"*) ;;
  *) bad "setup.sh from stdin didn't say how to run it: $out" ;;
esac

mkdir -p "$T/elsewhere/host/sandbox-git"
echo 'echo SOURCED-FROM-HERE' >"$T/elsewhere/host/sandbox-git/helpers.sh"
out="$(cd "$T/elsewhere" && "$BASH" -s -- --help <"$REPO_DIR/sandbox-git" 2>&1)"
case "$out" in
  *SOURCED-FROM-HERE*) bad "sandbox-git from stdin loaded its parts from the folder it was run in" ;;
  *"Run sandbox-git from the repo by its path"*) ;;
  *) bad "sandbox-git from stdin didn't say how to run it: $(head -n 2 <<<"$out")" ;;
esac

# From stdin in the repo folder too, with the shell run as plain bash: it would take ./bash for itself,
# in the folder where it found its parts
for tool in setup.sh sandbox-git; do
    out="$(cd "$REPO_DIR" && exec -a bash "$BASH" -s -- --help <"$tool" 2>&1)"
    case "$out" in
      *Usage*) bad "$tool from stdin in the repo folder ran: $(head -n 2 <<<"$out")" ;;
      *"Run $tool from the repo by its path"*) ;;
      *) bad "$tool from stdin in the repo folder ran: $(head -n 2 <<<"$out")" ;;
    esac
done
# A copy outside the repo says why it stops
mkdir -p "$T/copy"
for tool in setup.sh sandbox-git; do
    cp "$REPO_DIR/$tool" "$T/copy/$tool"
    out="$("$BASH" "$T/copy/$tool" --help 2>&1)"
    case "$out" in
      *"copied out of the repo"*) ;;
      *) bad "a copy of $tool outside the repo didn't say why it stops: $(head -n 2 <<<"$out")" ;;
    esac
done

[ "$FAILED" -ne 0 ] || echo "setup.sh and sandbox-git through a symlink: ok"
exit "$FAILED"
