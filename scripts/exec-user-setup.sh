#!/usr/bin/env bash
# Provision the sabo-exec sandbox user + group-writable worktrees
# (sonnet-audit-2 P2-6a, S1-A option A step 1 of 2; the setpriv drop seam
# in spawn arms is P2-6b). Idempotent: every action is guarded and
# printed as a 'plan: ...' line under --dry-run.
#
# Invoker capture: the invoking user is added to sabo-exec (step c). It
# is captured BEFORE any sudo re-exec into SABO_SETUP_INVOKER
# (pass-through env on the sudo command line) with SUDO_USER (sudo sets
# it itself) and plain `id -un` as fallbacks.
#
# Usage: exec-user-setup.sh [--repo <dir>]... [--dry-run]
#   --repo <dir>  worktree to group-share (repeatable; default: the
#                 workspace root, i.e. parent of this script's dir)
#   --dry-run     print planned commands (with match counts for the
#                 find-based permission passes), execute nothing
# Requires root: re-execs via `sudo -n` when possible, else dies 64.
set -euo pipefail

GROUP="sabo-exec"
SANDBOX_USER="sabo-exec"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"

usage() {
  echo "usage: exec-user-setup.sh [--repo <dir>]... [--dry-run]" >&2
}

ORIG_ARGS=("$@")
REPOS=(); DRY_RUN=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || { echo "exec-user-setup: --repo needs a value" >&2; usage; exit 2; }; REPOS+=("$2"); shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "exec-user-setup: unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done
[ "${#REPOS[@]}" -gt 0 ] || REPOS=("$ROOT")

# Invoker (pre-sudo): explicit pass-through, else SUDO_USER, else id -un.
INVOKER="${SABO_SETUP_INVOKER:-${SUDO_USER:-$(id -un)}}"

# Privilege: re-exec via passwordless sudo once, else refuse.
if [ "$(id -u)" != "0" ]; then
  if [ "${SABO_SETUP_REEXEC:-}" != "1" ] && sudo -n true 2>/dev/null; then
    exec sudo -n SABO_SETUP_INVOKER="$INVOKER" SABO_SETUP_REEXEC=1 "$SCRIPT_PATH" "${ORIG_ARGS[@]}"
  fi
  echo "exec-user-setup: must run as root or via sudo -n (try: sudo -n $SCRIPT_PATH ...)" >&2
  exit 64
fi

run() { # <cmd...>: plan-line in dry-run, execute otherwise
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'plan:'
    printf ' %q' "$@"
    printf '\n'
  else
    printf 'exec:'
    printf ' %q' "$@"
    printf '\n'
    "$@"
  fi
}

# a) group
if getent group "$GROUP" >/dev/null 2>&1; then
  [ "$DRY_RUN" -eq 1 ] && printf 'plan: group %s exists, skip groupadd\n' "$GROUP"
else
  run groupadd "$GROUP"
fi

# b) system user (no home, nologin shell, primary group = sandbox group)
if id "$SANDBOX_USER" >/dev/null 2>&1; then
  [ "$DRY_RUN" -eq 1 ] && printf 'plan: user %s exists, skip useradd\n' "$SANDBOX_USER"
else
  run useradd --system --no-create-home --shell /usr/sbin/nologin --gid "$GROUP" "$SANDBOX_USER"
fi

# c) invoker membership (skip when invoker is root or already a member)
if [ "$INVOKER" != "root" ]; then
  if id -nG "$INVOKER" 2>/dev/null | tr ' ' '\n' | grep -qx "$GROUP"; then
    [ "$DRY_RUN" -eq 1 ] && printf 'plan: invoker %s already in %s, skip usermod\n' "$INVOKER" "$GROUP"
  else
    run usermod -aG "$GROUP" "$INVOKER"
  fi
fi

# d) runtime root (child XDG/session dirs live here from P2-6b on):
# 2770 = setgid + group rwx, so invoker-in-group and sabo-exec can both
# create per-run dirs inside it (setgid keeps new dirs group-owned).
RUNTIME_ROOT="${EXEC_RUNTIME_ROOT:-$ROOT/.opencode-exec-sessions}"
run mkdir -p "$RUNTIME_ROOT"
run chgrp "$GROUP" "$RUNTIME_ROOT"
run chmod 2770 "$RUNTIME_ROOT"

# e) per-repo group sharing: group owns everything EXCEPT the state
# trees at the repo root (.opencode-exec, .opencode-exec-sessions,
# .dsh-home -- owner-only 0700 ledgers/state must NEVER become
# group-writable by sabo-exec, or S1 ledger-write reopens for the
# sandbox user). Traversal is find-based with those trees pruned by
# exact root-relative path; symlinks are never followed (find -P
# default, chgrp -h changes links themselves). Dirs get g+rw with
# setgid (new files inherit the group), files g+w EXCEPT git pack
# files (.git/objects/pack/* keeps its modes: read-only object stores
# must stay immutable in contents).
for REPO in "${REPOS[@]}"; do
  [ -d "$REPO" ] || { echo "exec-user-setup: --repo not a directory: $REPO" >&2; exit 64; }
  # Canonicalize BEFORE building prune patterns: a trailing-slash
  # --repo (dir/) makes find emit single-slash paths that never match
  # "$REPO/.opencode-exec" -- the state trees would be traversed and
  # chgrp/chmodded. pwd -P also resolves '.'/'..' and symlinks.
  REPO="$(cd "$REPO" && pwd -P)"
  _prune=(-path "$REPO/.opencode-exec" -prune -o -path "$REPO/.opencode-exec-sessions" -prune -o -path "$REPO/.dsh-home" -prune -o)
  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'plan: find %q (.opencode-exec, .opencode-exec-sessions, .dsh-home pruned at repo root) -exec chgrp -h %s {} +
' "$REPO" "$GROUP"
    _ndirs="$(find "$REPO" "${_prune[@]}" -type d | wc -l)"
    printf 'plan: find %q -type d -exec chmod g+rw,g+s {} + (%s dirs, state trees pruned)
' "$REPO" "$_ndirs"
    _nfiles="$(find "$REPO" "${_prune[@]}" -type f ! -path '*/.git/objects/pack/*' | wc -l)"
    printf 'plan: find %q -type f ! -path %s -exec chmod g+w {} + (%s files, pack files and state trees excluded)
' "$REPO" "'*/.git/objects/pack/*'" "$_nfiles"
  else
    printf 'exec: find %q (state trees pruned) -exec chgrp -h %s {} +
' "$REPO" "$GROUP"
    find "$REPO" "${_prune[@]}" -exec chgrp -h "$GROUP" {} +
    printf 'exec: find %q -type d -exec chmod g+rw,g+s {} + (state trees pruned)
' "$REPO"
    find "$REPO" "${_prune[@]}" -type d -exec chmod g+rw,g+s {} +
    printf 'exec: find %q -type f ! -path %s -exec chmod g+w {} + (pack files and state trees excluded)
' "$REPO" "'*/.git/objects/pack/*'"
    find "$REPO" "${_prune[@]}" -type f ! -path '*/.git/objects/pack/*' -exec chmod g+w {} +
  fi
done

printf 'exec-user-setup: done (user=%s group=%s invoker=%s dry-run=%s)\n' "$SANDBOX_USER" "$GROUP" "$INVOKER" "$DRY_RUN"
