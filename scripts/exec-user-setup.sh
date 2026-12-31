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
# Usage: exec-user-setup.sh [--repo <dir>]... [--dry-run] [--egress|--egress-remove]
#   --repo <dir>  worktree to group-share (repeatable; default: the
#                 workspace root, i.e. parent of this script's dir)
#   --dry-run     print planned commands (with match counts for the
#                 find-based permission passes), execute nothing
#   --egress      install the per-user egress firewall for the sandbox
#                 uid (iptables owner-match drop, else nft skuid drop;
#                 idempotent flush+rebuild; repo args ignored)
#   --egress-remove  teardown the egress rules (idempotent when absent;
#                 with --egress both given, remove runs first)
# Requires root: re-execs via `sudo -n` when possible, else dies 64.
set -euo pipefail

GROUP="sabo-exec"
SANDBOX_USER="sabo-exec"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"

usage() {
  echo "usage: exec-user-setup.sh [--repo <dir>]... [--dry-run] [--egress|--egress-remove]" >&2
}

# Sandbox username for egress rules: workspace.conf EXEC_SANDBOX_USER
# (commented form via conf-lib beside this script), fallback sabo-exec.
if ! declare -F conf_value >/dev/null 2>&1 && [ -f "$SCRIPT_DIR/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/conf-lib.sh"
fi
EGRESS_USER=""
if declare -F conf_value >/dev/null 2>&1; then
  EGRESS_USER="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_SANDBOX_USER)"
fi
[ -n "$EGRESS_USER" ] || EGRESS_USER="$SANDBOX_USER"

ORIG_ARGS=("$@")
REPOS=(); DRY_RUN=0; EGRESS_INSTALL=0; EGRESS_REMOVE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || { echo "exec-user-setup: --repo needs a value" >&2; usage; exit 2; }; REPOS+=("$2"); shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --egress) EGRESS_INSTALL=1; shift ;;
    --egress-remove) EGRESS_REMOVE=1; shift ;;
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

# --- Egress firewall (P2-7): per-user OUTPUT drop for the sandbox uid.
# Mechanism: iptables (owner match) preferred, nft (meta skuid) fallback;
# SABO_EGRESS_MECHANISM=iptables|nft overrides auto-detection (test seam).
egress_mechanism() {
  if [ -n "${SABO_EGRESS_MECHANISM:-}" ]; then
    case "$SABO_EGRESS_MECHANISM" in
      iptables|nft) printf '%s' "$SABO_EGRESS_MECHANISM"; return 0 ;;
      *) echo "exec-user-setup: unknown SABO_EGRESS_MECHANISM=$SABO_EGRESS_MECHANISM (want iptables|nft)" >&2; exit 64 ;;
    esac
  fi
  if command -v iptables >/dev/null 2>&1; then printf 'iptables'; return 0; fi
  if command -v nft >/dev/null 2>&1; then printf 'nft'; return 0; fi
  return 1
}

egress_probe_permission() { # <mechanism>: die64 when listing rules is denied (NET_ADMIN/root)
  case "$1" in
    iptables)
      iptables -L OUTPUT >/dev/null 2>&1 || {
        echo "exec-user-setup: cannot list iptables rules (root + NET_ADMIN required; this container may lack the iptables binary or the capability); refusing" >&2
        exit 64
      } ;;
    nft)
      nft list ruleset >/dev/null 2>&1 || {
        echo "exec-user-setup: cannot list nft ruleset (root + NET_ADMIN required; this container may lack the nft binary or the capability); refusing" >&2
        exit 64
      } ;;
  esac
}

egress_run() { # <cmd...>: run() with die64 context on failure (install build/swap steps)
  run "$@" || {
    echo "exec-user-setup: egress step failed: $* (live rules untouched if failure was before the jump swap / nft apply); refusing" >&2
    exit 64
  }
}

egress_build_step() { # <build-chain> <cmd...>: run one build step; on failure remove the partial (unjumped) build chain and die64 with live jumps/chains untouched
  local _build="$1"; shift
  run "$@" || {
    echo "exec-user-setup: egress build step failed: $* (partial build chain $_build removed; live jumps/chains untouched); refusing" >&2
    iptables -F "$_build" >/dev/null 2>&1 || true
    iptables -X "$_build" >/dev/null 2>&1 || true
    exit 64
  }
}

egress_install_iptables() { # <uid>: shadow-swap install (P2-7 fix): build an unjumped shadow chain completely, insert its jump at OUTPUT 1 (drop active from here on), delete other jumps/chains, rename build -> SABO-EGRESS (real iptables rewrites jump references on -E; NO insert/delete after rename)
  local _uid="$1" _build="" _jt_canonical=0 _jt_new=0 _jt_tmp=0 _other=""
  iptables -C OUTPUT -j SABO-EGRESS >/dev/null 2>&1 && _jt_canonical=1
  iptables -C OUTPUT -j SABO-EGRESS-NEW >/dev/null 2>&1 && _jt_new=1
  iptables -C OUTPUT -j SABO-EGRESS-TMP >/dev/null 2>&1 && _jt_tmp=1
  if [ "$_jt_new" -eq 0 ]; then
    _build="SABO-EGRESS-NEW"
  elif [ "$_jt_tmp" -eq 0 ]; then
    _build="SABO-EGRESS-TMP"
  else
    echo "exec-user-setup: both shadow chains are jumped-to (inconsistent state); refusing to guess — remove jumps manually (iptables -D OUTPUT -j SABO-EGRESS-NEW/-TMP) and retry" >&2
    exit 64
  fi
  # Build phase: NO jump touched. Flush+delete a stale unjumped build chain first.
  if iptables -L "$_build" >/dev/null 2>&1; then
    egress_build_step "$_build" iptables -F "$_build"
    egress_build_step "$_build" iptables -X "$_build"
  fi
  egress_build_step "$_build" iptables -N "$_build"
  egress_build_step "$_build" iptables -A "$_build" -o lo -j RETURN
  egress_build_step "$_build" iptables -A "$_build" -m owner --uid-owner "$_uid" -j DROP
  # Swap point: build chain shadows any older jump below it (drop always active from here on).
  egress_run iptables -I OUTPUT 1 -j "$_build"
  # Delete jumps to the other two names (re-probed now; while-loop per
  # name: duplicate jumps from manual/prior failed states must all go,
  # or the later -X dies "chain still referenced").
  for _other in SABO-EGRESS SABO-EGRESS-NEW SABO-EGRESS-TMP; do
    [ "$_other" = "$_build" ] && continue
    while iptables -C OUTPUT -j "$_other" >/dev/null 2>&1; do
      egress_run iptables -D OUTPUT -j "$_other"
      if [ "$DRY_RUN" -eq 1 ]; then break; fi
    done
  done
  # Flush+delete the other two chains when present.
  for _other in SABO-EGRESS SABO-EGRESS-NEW SABO-EGRESS-TMP; do
    [ "$_other" = "$_build" ] && continue
    if iptables -L "$_other" >/dev/null 2>&1; then
      egress_run iptables -F "$_other"
      egress_run iptables -X "$_other"
    fi
  done
  # Rename last: real iptables updates jump references; no insert/delete after.
  if ! run iptables -E "$_build" SABO-EGRESS; then
    echo "exec-user-setup: rename $_build -> SABO-EGRESS failed; jump still targets the intact build chain (drop preserved), next install recovers; refusing" >&2
    exit 64
  fi
}

egress_remove_iptables() { # delete jumps to all three names (probed), flush+delete all three chains; idempotent when absent
  local _name=""
  for _name in SABO-EGRESS SABO-EGRESS-NEW SABO-EGRESS-TMP; do
    while iptables -C OUTPUT -j "$_name" >/dev/null 2>&1; do
      run iptables -D OUTPUT -j "$_name"
      if [ "$DRY_RUN" -eq 1 ]; then break; fi
    done
  done
  for _name in SABO-EGRESS SABO-EGRESS-NEW SABO-EGRESS-TMP; do
    if iptables -L "$_name" >/dev/null 2>&1; then
      run iptables -F "$_name"
      run iptables -X "$_name"
    fi
  done
}

egress_install_nft() { # <uid>: single-transaction replace from a temp file (check first, then one apply; failure leaves the live table untouched)
  local _tmp=""
  _tmp="$(mktemp)" || { echo "exec-user-setup: mktemp failed for nft ruleset file; refusing" >&2; exit 64; }
  cat >"$_tmp" <<EOF
table inet sabo_egress
flush table inet sabo_egress
add chain inet sabo_egress output { type filter hook output priority 0; policy accept; }
add rule inet sabo_egress output oifname "lo" accept
add rule inet sabo_egress output meta skuid $1 drop
EOF
  if ! run nft -c -f "$_tmp"; then
    rm -f "$_tmp"
    echo "exec-user-setup: nft syntax check failed (nft -c -f); live table untouched; refusing" >&2
    exit 64
  fi
  if ! run nft -f "$_tmp"; then
    rm -f "$_tmp"
    echo "exec-user-setup: nft apply failed (nft -f); transaction aborted, live table untouched; refusing" >&2
    exit 64
  fi
  rm -f "$_tmp"
}

egress_remove_nft() {
  if nft list table inet sabo_egress >/dev/null 2>&1; then
    run nft delete table inet sabo_egress
  fi
}

if [ "$EGRESS_INSTALL" -eq 1 ] || [ "$EGRESS_REMOVE" -eq 1 ]; then
  _egress_mech="$(egress_mechanism)" || {
    echo "exec-user-setup: no egress firewall tooling found (need iptables with owner match or nftables; neither binary present, or NET_ADMIN missing); refusing" >&2
    exit 64
  }
  egress_probe_permission "$_egress_mech"
  _egress_uid="$(id -u "$EGRESS_USER" 2>/dev/null)" || {
    echo "exec-user-setup: cannot resolve uid for sandbox user '$EGRESS_USER'; provision it first (run without --egress) or set EXEC_SANDBOX_USER; refusing" >&2
    exit 64
  }
  case "$_egress_uid" in ''|*[!0-9]*) echo "exec-user-setup: resolved uid for '$EGRESS_USER' is not numeric; refusing" >&2; exit 64 ;; esac
  if [ "$EGRESS_REMOVE" -eq 1 ]; then
    case "$_egress_mech" in
      iptables) egress_remove_iptables ;;
      nft) egress_remove_nft ;;
    esac
  fi
  if [ "$EGRESS_INSTALL" -eq 1 ]; then
    case "$_egress_mech" in
      iptables) egress_install_iptables "$_egress_uid" ;;
      nft) egress_install_nft "$_egress_uid" ;;
    esac
  fi
  printf 'exec-user-setup: egress %s done (mechanism=%s uid=%s dry-run=%s)\n' "$([ "$EGRESS_REMOVE" -eq 1 ] && printf 'remove' || printf 'install')" "$_egress_mech" "$_egress_uid" "$DRY_RUN"
  exit 0
fi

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
