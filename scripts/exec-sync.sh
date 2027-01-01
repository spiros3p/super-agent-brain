#!/usr/bin/env bash
# shellcheck shell=bash
# exec-sync.sh - repo-sync helpers extracted from opencode-exec.sh
# (seam-splits S2; crash_recover_dirty is new in S3, sonnet-audit).
# Function bodies verbatim from entry (except crash_recover_dirty).
# Sourced only by opencode-exec.sh: function definitions, no exec side effects.
#
# Globals contract:
#   Read: ROOT, REAL_DIR, BASE, BRANCH, BRANCH_CREATED, START_BRANCH,
#     CURRENT_BRANCH, TICKET, STATE_ROOT, _dirty_tree (check_branch_base /
#     restore_on_preexec_fail / sync_and_attach / attach_branch /
#     crash_recover_dirty; ${VAR:-} guards kept). REPO_LOG and
#     OPENCODE_EXEC_TICKET_BIN are reached via sibling
#     dirty_finish_ticket (exec-outcome.sh), not read here directly.
#   Written: BRANCH, BASE, BASE_REF, BASE_HEAD_REF (sync_and_attach),
#     BRANCH_CREATED (attach_branch), START_BRANCH, CURRENT_BRANCH,
#     RESTORE_BRANCH, _restored_current (crash_recover_dirty);
#     otherwise none (stdout/rc only), except restore_on_preexec_fail
#     clears the EXIT trap and checkouts/deletes branches via git, and
#     attach_branch arms the pre-exec EXIT trap
#     (trap restore_on_preexec_fail EXIT).
#   FDs touched: none directly (trap state only, in
#     restore_on_preexec_fail / attach_branch); ledger_append_locked
#     acquires/releases the dispatch-log flock internally
#     (crash_recover_dirty ledger row).
#   External commands: tr (repo_slug); git status + grep (dirty_lines);
#     git remote get-url + awk (dispatch_repo_of); git config
#     (check_branch_base); git checkout/branch (restore_on_preexec_fail);
#     git rev-parse/diff/status, sha256sum, awk, sort, find, mktemp, rm,
#     readlink (plan_snapshot_digest); git remote set-head, fetch --prune,
#     rev-parse, symbolic-ref, config, checkout, checkout -b (sync_and_attach,
#     attach_branch); git log/stash push/rev-parse/checkout, date, grep -c
#     (crash_recover_dirty, plus sibling dirty_finish_ticket from
#     exec-outcome.sh and ledger_append_locked from ledger-lib.sh);
#     die (entry helper) on git failures in the sync phases.
#     Builtin printf throughout.

# Per-repo hard gate: exclusive flock on a per-repo lock, held for the
# lifetime of the executor. The queue
# (repo-queue.sh) is the waiting room; this lock is the enforcement:
# at most one running executor per repo.
repo_slug() {
  local rel="$1"
  if [ "$rel" = "$ROOT" ]; then
    printf 'platform'
  else
    printf '%s' "${rel#$ROOT/}" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_'
  fi
}

# Shared dirty-lines helper (Must-fix 1): at the platform root, live
# orchestrator state (ATTENTION.md, RISK-LOG.md) never blocks a dispatch
# and never blocks the post-run branch restore; child repo checks stay
# strict. Both the pre-dispatch gate and the post-run restore check use
# this helper so a dirty ATTENTION.md at the platform root still restores
# the branch after a run. Fail closed (E1): on git status failure this
# returns nonzero with empty output; callers propagate it distinctly
# (pre-exec gate refuses; restore paths treat the tree as dirty/unknown).
# The ATTENTION/RISK-LOG exemption applies only to successful output.
dirty_lines() {
  local _d="${1:-$REAL_DIR}"
  local _out _rc=0
  _out="$(git -C "$_d" status --porcelain 2>/dev/null)" || _rc=$?
  if [ "$_rc" -ne 0 ]; then
    return "$_rc"
  fi
  if [ "$_d" = "$(cd "$ROOT" && pwd -P)" ]; then
    _out="$(printf '%s\n' "$_out" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
  fi
  printf '%s' "$_out"
}

# Owner/repo from the dispatch dir origin URL (https or ssh form; a
# local-path remote contributes its owner/repo tail). Empty when
# underivable.
dispatch_repo_of() { # <dir>
  local _r=""
  _r="$(git -C "$1" remote get-url origin 2>/dev/null || true)"
  _r="${_r%.git}"
  _r="${_r%/}"
  case "$_r" in
    *://*) _r="${_r#*://*/}" ;;
    *@*:*) _r="${_r#*:}" ;;
  esac
  case "$_r" in
    */*) ;;
    *) printf ''; return 0 ;;
  esac
  case "$_r" in
    /*) _r="$(printf '%s' "$_r" | awk -F/ '{print $(NF-1)"/"$NF}')" ;;
  esac
  if [[ "$_r" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    printf '%s' "$_r"
  fi
}

# Recorded-base guard (incident 2026-11-24): a merge-base ancestry check
# false-refuses a merely-behind branch (base advanced after the cut), then
# lies that the merge-base is not on origin/<base>. Track the base instead:
# the wrapper records it at branch creation
# (git config branch.<name>.opencodeBase). Refuse ONLY on recorded mismatch.
# A merely-behind branch (recorded == current BASE) PASSES. Legacy branches
# with no record refuse once with the record command.
check_branch_base() {
  local _b="$1" _rec=""
  _rec="$(git -C "$REAL_DIR" config --get "branch.${_b}.opencodeBase" 2>/dev/null || true)"
  if [ -n "$_rec" ]; then
    if [ "$_rec" != "$BASE" ]; then
      die "refusing dispatch on wrong-base branch $_b in $REAL_DIR: recorded base $_rec differs from current base $BASE (expected origin/$BASE); merge origin/$BASE into $_b and rerun; the owner must authorize a resume"
    fi
  else
    die "refusing dispatch on branch $_b with no recorded base in $REAL_DIR: confirm the base is $BASE, then record it (git config branch.${_b}.opencodeBase $BASE) and rerun; the owner must authorize a resume"
  fi
}

# Post-attach pre-exec failures (redaction/config die) would strand the
# checkout on the ticket branch; the EXIT trap below restores START_BRANCH
# (tree-clean, as post-run restore) and deletes a branch this run created.
restore_on_preexec_fail() {
  trap - EXIT
  # P2-5: stop the model proxy if one is running (warn-only; the proxy's
  # parent-pid watchdog also reaps it when this process exits).
  if declare -F stop_model_proxy >/dev/null 2>&1; then
    stop_model_proxy || echo "opencode-exec: WARN: model proxy stop during pre-exec restore failed; continuing restore" >&2
  fi
  local _target="${START_BRANCH:-$BASE}" _dl_rc=0 _dl_out=""
  # E1: a failed git status is dirty/unknown here too: never check out
  # over a tree whose state could not be read.
  _dl_out="$(dirty_lines "$REAL_DIR")" || _dl_rc=$?
  if [ "$_dl_rc" -eq 0 ] && [ -z "$_dl_out" ]; then
    git -C "$REAL_DIR" checkout --quiet "$_target" 2>/dev/null || true
  fi
  if [ "$BRANCH_CREATED" = "1" ]; then
    git -C "$REAL_DIR" branch -D "$BRANCH" >/dev/null 2>&1 || true
  fi
}

# Plan-lane lockdown (sonnet-phase1 S1): content-aware snapshot after the
# sync preamble/branch-attach (clean tree already enforced pre-attach,
# exempt-aware) and immediately before spawn. The digest covers HEAD, a
# streamed sha256 of `git diff --binary HEAD` (staged+unstaged tracked,
# incl. already-dirty exempt files such as ATTENTION.md), and the sha256
# of every untracked path from `git status --porcelain -z` ?? records
# (NUL-safe: no C-quoting blind spot; rename/copy source records skipped;
# sorted; symlinks hash as `LINK <rel> -> <target>` lines; a path truly
# absent between listing and hashing hashes as a MISSING marker).
# The post-run check recomputes the same digest and fails on any drift --
# a bare porcelain listing cannot see appends to an already-dirty or
# already-untracked file, the content digest can. Wrapper state under
# .opencode-exec postdates this only via the gitignored state dir, which
# porcelain already excludes. Prints the digest; nonzero on any git /
# hash failure (exactly one `status --porcelain -z` call per snapshot).
plan_snapshot_digest() {
  local _d="$1" _head="" _diff_hash="" _out="" _h="" _f="" _rel="" _nentries=0
  local _status_file="" _paths_file="" _sorted_file="" _rec="" _xy="" _path="" _target="" _skip_next=0
  _head="$(git -C "$_d" rev-parse HEAD 2>/dev/null)" || return 1
  _diff_hash="$(git -C "$_d" diff --binary HEAD 2>/dev/null | sha256sum 2>/dev/null)" || return 1
  _diff_hash="${_diff_hash%% *}"
  [ -n "$_diff_hash" ] || return 1
  _status_file="$(mktemp 2>/dev/null)" || return 1
  _paths_file="$(mktemp 2>/dev/null)" || { rm -f "$_status_file"; return 1; }
  _sorted_file="$(mktemp 2>/dev/null)" || { rm -f "$_status_file" "$_paths_file"; return 1; }
  if ! git -C "$_d" status --porcelain -z >"$_status_file" 2>/dev/null; then
    rm -f "$_status_file" "$_paths_file" "$_sorted_file"; return 1
  fi
  # -z records are NUL-separated `XY <path>` with no C-quoting; a rename/copy
  # record (R/C in XY) is followed by a bare source-path record: skip it.
  # Only ?? paths are collected.
  while IFS= read -r -d '' _rec || [ -n "${_rec:-}" ]; do
    if [ "$_skip_next" -eq 1 ]; then _skip_next=0; continue; fi
    _xy="${_rec:0:2}"
    case "$_xy" in *R*|*C*) _skip_next=1 ;; esac
    if [ "$_xy" = '??' ]; then
      printf '%s\0' "${_rec:3}" >>"$_paths_file" \
        || { rm -f "$_status_file" "$_paths_file" "$_sorted_file"; return 1; }
    fi
  done <"$_status_file"
  if ! LC_ALL=C sort -z "$_paths_file" >"$_sorted_file" 2>/dev/null; then
    rm -f "$_status_file" "$_paths_file" "$_sorted_file"; return 1
  fi
  rm -f "$_status_file" "$_paths_file"
  while IFS= read -r -d '' _path || [ -n "${_path:-}" ]; do
    [ -n "$_path" ] || continue
    if [ -L "$_d/$_path" ]; then
      _target="$(readlink "$_d/$_path" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
      _out="${_out}LINK ${_path} -> ${_target}"$'\n'
    elif [ -f "$_d/$_path" ]; then
      _h="$(sha256sum "$_d/$_path" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
      _out="${_out}${_path} ${_h%% *}"$'\n'
    elif [ -d "$_d/$_path" ]; then
      _nentries=0
      while IFS= read -r -d '' _f; do
        _rel="${_f#"$_d"/}"
        if [ -L "$_f" ]; then
          _target="$(readlink "$_f" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
          _out="${_out}LINK ${_rel} -> ${_target}"$'\n'
        else
          _h="$(sha256sum "$_f" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
          _out="${_out}${_rel} ${_h%% *}"$'\n'
        fi
        _nentries=$((_nentries + 1))
      done < <(find "$_d/$_path" \( -type f -o -type l \) -print0 2>/dev/null | LC_ALL=C sort -z 2>/dev/null)
      if [ "$_nentries" -eq 0 ]; then
        _out="${_out}${_path} MISSING"$'\n'
      fi
    else
      _out="${_out}${_path} MISSING"$'\n'
    fi
  done <"$_sorted_file"
  rm -f "$_sorted_file"
  printf 'HEAD %s\nDIFF %s\nUNTRACKED\n%s' "$_head" "$_diff_hash" "$_out" \
    | sha256sum 2>/dev/null | awk '{print $1}'
}

# sync_and_attach: fetch + base resolution (globals: BRANCH BASE BASE_REF START_BRANCH)
sync_and_attach() {
# Sync + safe-attach (ADR-009): the main checkout is the executor seat.
# Fetch, require a clean tree, then attach branch opencode/<ticket> without
# ever moving it (-B is forbidden): on the right branch proceed; existing
# branch checks out as-is; missing branch is created from the base.
# Fail-closed base (incident 2026-11-24): a stale cached
# refs/remotes/origin/HEAD once cut a run from origin/main while the true
# default was dev (63 commits ahead), staging a 106-file / -62,725-line
# wrong-base diff. Refresh origin/HEAD before trusting it (ignore failure
# when offline), then verify refs/remotes/origin/$BASE exists before attach.
# Base identity uses the fully qualified refs/remotes/origin/$BASE ref so a
# stray local branch named origin/<base> cannot shadow the remote-tracking ref.
BRANCH="opencode/$TICKET"
BASE=""
# PF5 local-only (v1 step 7): NO origin remote -> skip set-head/fetch,
# attach from the local base (dev -> main -> master -> current branch).
# Repos WITH origin keep the remote flow below byte-identical.
if ! git -C "$REAL_DIR" remote get-url origin >/dev/null 2>&1; then
  local _lb=""
  # Recorded base first (v1s7 fix): a dispatch starting ON the ticket
  # branch (e.g. restored partial work for a fallback) must reuse the
  # base exec-sync recorded at branch creation, whatever its name.
  _lb="$(git -C "$REAL_DIR" config --get "branch.$BRANCH.opencodeBase" 2>/dev/null || true)"
  if [ -n "$_lb" ] && git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$_lb" >/dev/null 2>&1; then BASE="$_lb"; fi
  if [ -z "$BASE" ]; then
    for _lb in dev main master; do
      if git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$_lb" >/dev/null 2>&1; then BASE="$_lb"; break; fi
    done
  fi
  if [ -z "$BASE" ]; then BASE="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"; fi
  case "$BASE" in ''|opencode/*) BASE="main" ;; esac
  if ! git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$BASE" >/dev/null; then
    die "refusing dispatch in $REAL_DIR: local-only repo (no origin) base branch $BASE does not exist (BASE=$BASE); create the base branch before dispatch"
  fi
  BASE_REF="refs/heads/$BASE"
  echo "opencode-exec: local-only repo (no origin) in $REAL_DIR; using local base $BASE, fetch/push skipped (local commit only endpoint)" >&2
  return 0
fi
git -C "$REAL_DIR" remote set-head origin --auto >/dev/null 2>&1 || true
BASE_REF="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if [ -n "$BASE_REF" ]; then
  BASE="${BASE_REF#refs/remotes/origin/}"
elif git -C "$REAL_DIR" rev-parse --verify --quiet refs/remotes/origin/dev >/dev/null; then
  BASE="dev"
else
  BASE="main"
fi
git -C "$REAL_DIR" fetch --prune origin \
  || die "fetch failed in $REAL_DIR; sync before dispatch"
BASE_HEAD_REF="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if ! git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$BASE" >/dev/null; then
  die "refusing dispatch in $REAL_DIR: base branch origin/$BASE does not exist (origin/HEAD=${BASE_HEAD_REF:-unknown} BASE=$BASE); report the wrong default branch and fix it before dispatch"
fi
BASE_REF="refs/remotes/origin/$BASE"
return 0
}

# attach_branch: safe-attach + pre-exec trap arms (globals: BRANCH_CREATED START_BRANCH CURRENT_BRANCH)
_reconcile_ticket_remote() { # E2 (v1 step 2): shared local-vs-origin ticket reconciliation, pre-spawn: remote-ahead -> ff-only merge; local-ahead -> keep; diverged -> die64 naming divergence. No-op when no remote ticket branch.
  git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$BRANCH" >/dev/null 2>&1 || return 0
  local _local_sha="" _remote_sha=""
  _local_sha="$(git -C "$REAL_DIR" rev-parse --verify -q "refs/heads/$BRANCH^{commit}" 2>/dev/null || true)"
  _remote_sha="$(git -C "$REAL_DIR" rev-parse --verify -q "refs/remotes/origin/$BRANCH^{commit}" 2>/dev/null || true)"
  [ -n "$_local_sha" ] && [ -n "$_remote_sha" ] && [ "$_local_sha" != "$_remote_sha" ] || return 0
  if git -C "$REAL_DIR" merge-base --is-ancestor "$_local_sha" "$_remote_sha" 2>/dev/null; then
    git -C "$REAL_DIR" merge --ff-only "refs/remotes/origin/$BRANCH" >/dev/null 2>&1 \
      || die "cannot fast-forward local $BRANCH to origin/$BRANCH in $REAL_DIR; refusing (earlier remote work must be visible, never silently dropped)"
  elif git -C "$REAL_DIR" merge-base --is-ancestor "$_remote_sha" "$_local_sha" 2>/dev/null; then
    return 0 # local ahead: keep
  else
    die "refusing dispatch: local branch $BRANCH ($_local_sha) and origin/$BRANCH ($_remote_sha) have diverged in $REAL_DIR; merge origin/$BRANCH into $BRANCH or delete one branch (owner must authorize a resume); nothing spawned"
  fi
}

attach_branch() {
if [ "$CURRENT_BRANCH" = "$BRANCH" ]; then
  check_branch_base "$BRANCH"
  _reconcile_ticket_remote
  trap restore_on_preexec_fail EXIT
elif git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null; then
  # E2 resume order (v1 step 2): local branch first, then reconcile
  # against origin/<ticket> (shared with the already-on-branch arm).
  if git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$BRANCH" >/dev/null; then
    check_branch_base "$BRANCH"
    git -C "$REAL_DIR" checkout "$BRANCH" \
      || die "cannot attach existing branch $BRANCH in $REAL_DIR"
    trap restore_on_preexec_fail EXIT
    _reconcile_ticket_remote
  else
    check_branch_base "$BRANCH"
    git -C "$REAL_DIR" checkout "$BRANCH" \
      || die "cannot attach existing branch $BRANCH in $REAL_DIR"
    trap restore_on_preexec_fail EXIT
  fi
elif git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$BRANCH" >/dev/null; then
  # E2 resume: no local branch, remote ticket branch exists: resume it
  # (earlier work visible) instead of recreating from base.
  git -C "$REAL_DIR" checkout -b "$BRANCH" "refs/remotes/origin/$BRANCH" \
    || die "cannot resume $BRANCH from origin/$BRANCH in $REAL_DIR"
  trap restore_on_preexec_fail EXIT
  git -C "$REAL_DIR" config "branch.${BRANCH}.opencodeBase" "$BASE" \
    || die "cannot record base $BASE for branch $BRANCH in $REAL_DIR"
else
  # PF5: BASE_REF is refs/remotes/origin/$BASE with origin, refs/heads/$BASE local-only.
  git -C "$REAL_DIR" checkout -b "$BRANCH" "$BASE_REF" \
    || die "cannot create branch $BRANCH from origin/$BASE in $REAL_DIR"
  # shellcheck disable=SC2034 # read by restore_on_preexec_fail (exec-sync.sh)
  BRANCH_CREATED=1
  trap restore_on_preexec_fail EXIT
  git -C "$REAL_DIR" config "branch.${BRANCH}.opencodeBase" "$BASE" \
    || die "cannot record base $BASE for branch $BRANCH in $REAL_DIR"
fi
# C2 carrier (v1 step 2): pre-spawn ticket-branch HEAD for the outcome
# push guarantee (exec-outcome.sh reads $STATE/pre-spawn-head). Best
# effort: a missing carrier degrades to today's dirty-only path.
mkdir -p "$STATE" 2>/dev/null || true
git -C "$REAL_DIR" rev-parse HEAD >"$STATE/pre-spawn-head" 2>/dev/null || true
return 0
}

# crash_recover_dirty: same-ticket leftovers from a crashed/killed prior
# run (checkout still on opencode/<ticket>, tree dirty). Stashes the
# dirt under a named crash-recovery ref (finalize_run pathspec mirrored
# exactly), restores the base branch, files the dirty-finishes ledger
# row + ACTION ticket via the shared dirty-finish machinery, and WARNs
# with stash ref + unpushed count. rc0 recovered; nonzero = caller dies
# 64 fail-closed (never proceeds dirty). Reads entry-computed
# _dirty_tree; writes START_BRANCH/CURRENT_BRANCH/RESTORE_BRANCH.
crash_recover_dirty() {
  local _ts="" _unpushed="unknown" _stash_ref="" _stash_rc=0 _target="" _df_files="" _log_out="" _log_rc=0
  _ts="$(date +%s)"
  _log_out="$(git -C "$REAL_DIR" log --oneline "refs/remotes/origin/$BASE..HEAD" 2>/dev/null)" || _log_rc=$?
  if [ "$_log_rc" -ne 0 ]; then
    _unpushed="unknown"
  else
    _unpushed="$(printf '%s\n' "$_log_out" | grep -c . || true)"
    case "$_unpushed" in ''|*[!0-9]*) _unpushed="unknown" ;; esac
  fi
  _restored_current="$BRANCH"
  if [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
    git -C "$REAL_DIR" stash push --include-untracked -m "sabo crash-recovery ticket=$TICKET ts=$_ts" -- ':!ATTENTION.md' ':!RISK-LOG.md' >/dev/null 2>&1 || _stash_rc=$?
  else
    git -C "$REAL_DIR" stash push --include-untracked -m "sabo crash-recovery ticket=$TICKET ts=$_ts" >/dev/null 2>&1 || _stash_rc=$?
  fi
  [ "$_stash_rc" -eq 0 ] || return 1
  _stash_ref="$(git -C "$REAL_DIR" rev-parse 'stash@{0}' 2>/dev/null || true)"
  [ -n "$_stash_ref" ] || _stash_ref="unknown"
  if git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$BASE" >/dev/null 2>&1; then
    _target="$BASE"
  else
    # No local base branch: recreate it from origin/$BASE so the
    # restored checkout (and post-run restore) lands on a real branch,
    # never a detached HEAD (S3 fix).
    if ! git -C "$REAL_DIR" branch "$BASE" "origin/$BASE" >/dev/null 2>&1; then
      echo "opencode-exec: FAIL: crash recovery for ticket $TICKET in $REAL_DIR: cannot create local base branch $BASE from origin/$BASE after stash; leftovers already stashed safely as $_stash_ref (git -C $REAL_DIR stash list)" >&2
      return 1
    fi
    _target="$BASE"
  fi
  if ! git -C "$REAL_DIR" checkout -q "$_target" >/dev/null 2>&1; then
    echo "opencode-exec: FAIL: crash recovery for ticket $TICKET in $REAL_DIR: checkout of $_target after stash failed; leftovers already stashed safely as $_stash_ref (git -C $REAL_DIR stash list)" >&2
    return 1
  fi
  START_BRANCH="$_target"
  CURRENT_BRANCH="$_target"
  # shellcheck disable=SC2034 # RESTORE_BRANCH read by dirty_finish_ticket (exec-outcome.sh)
  RESTORE_BRANCH="$_target"
  _df_files="$(printf '%s\n' "${_dirty_tree:-}" | grep -c . || true)"
  ledger_append_locked "$STATE_ROOT/dirty-finishes.tsv" \
    "$(printf 'ts_epoch\tts_iso\tticket\tdir\tbranch\tstash_ref\tdirty_files\texec_rc')" \
    "$_ts" "$(date -u +%FT%TZ)" "$TICKET" "$REAL_DIR" "$BRANCH" "$_stash_ref" "${_df_files:-0}" "crash-recovery" \
    || echo "opencode-exec: WARN: could not append crash-recovery ledger row to $STATE_ROOT/dirty-finishes.tsv for ticket $TICKET; dispatch proceeds" >&2
  if command -v dirty_finish_ticket >/dev/null 2>&1; then
    dirty_finish_ticket "$_stash_ref" || true
  else
    echo "opencode-exec: WARN: dirty_finish_ticket unavailable; crash-recovery ACTION ticket not filed for $TICKET" >&2
  fi
  echo "opencode-exec: WARN: crash recovery for ticket $TICKET in $REAL_DIR: stashed dirty leftovers as $_stash_ref (unpushed=$_unpushed); restored $_target; recover with 'git -C $REAL_DIR stash list' / 'git stash apply $_stash_ref'" >&2
  return 0
}
