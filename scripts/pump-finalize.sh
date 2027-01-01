#!/usr/bin/env bash
# shellcheck shell=bash
# pump-finalize.sh - per-ticket finalize step extracted from queue-pump.sh
# (seam-splits S5). run_one_finalize body verbatim except the critic
# block, extracted as critic_verdict() above it (verbatim block, called
# at the same point with the same globals; its return-2 becomes the
# caller's return 2). Sourced only by queue-pump.sh.
# Never call run_one_finalize in a subshell (PREP_* restore is caller-side).
#
# PREP_* contract: # Batch state (main-owned; run_one_prepare fills PREP_*, main snapshots
# them into B_* arrays per spawned ticket, run_one_finalize restores).
# run_one_finalize is read-only w.r.t. PREP_* (snapshots them into locals).
#
# Globals contract:
#   Read: PREP_REPO, PREP_TICKET, PREP_LANE, PREP_HAVE_DIR, PREP_TIP_BEFORE,
#     PREP_PIDFILE, PREP_JOB_ID, PREP_EXEC_PID, PREP_START_TS, QUEUE_BIN,
#     ROOT; critic_verdict additionally reads caller locals lane,
#     have_dir, tip_before, ticket, repo, pidfile (dynamic scope).
#   Written: _marker_now, _critic_rc (globals); rc only otherwise
#     (0 done, 2 continue). Locals: run_one_finalize exec_code/repo/
#     ticket/lane/have_dir/tip_before/pidfile/JOB_ID/exec_pid/start_ts/
#     _cp/_cs/_cj/_cm; critic_verdict critic_agent/critic_dir/
#     critic_dirty/critic_reason/base_ref/base_name/evidence/merge_base/
#     critic_dirty_rc/critic_status_failed/_critic_head_ref/
#     _critic_cand/tip_after.
#   FDs touched: none.
#   External commands: bash "$QUEUE_BIN", git, jq (lane agent
#     lookup), cut, grep, rm, printf; sibling write_sidecar_marker
#     (pump-queue.sh).

critic_verdict() {
  # Post-run critics (editing lanes only): an exit-0 build must land a
  # commit, not just claim done. Plan lanes never edit, so they skip both.
  local critic_agent=""
  if [ -n "$lane" ] && [ -f "$ROOT/opencode/models/$lane.json" ]; then
    critic_agent="$(jq -r '.agent // "build"' "$ROOT/opencode/models/$lane.json" 2>/dev/null || true)"
  fi
  # Unreadable/missing lane file cannot prove a plan lane: fail closed
  # as editing (opencode-exec.sh defaults a missing .agent to build).
  if [ "$critic_agent" != "plan" ]; then
    local critic_dir="$have_dir" critic_dirty="" critic_reason=""
    local base_ref="" base_name="" evidence="" merge_base=""
    # E1 fail closed: a failed git status blocks with a named
    # git-status-failed reason (sentinel below), never reads as clean.
    # The platform-root exemption applies only to successful output.
    local critic_dirty_rc=0 critic_status_failed=0
    critic_dirty="$(git -C "$critic_dir" status --porcelain 2>/dev/null)" || critic_dirty_rc=$?
    if [ "$critic_dirty_rc" -ne 0 ]; then
      critic_status_failed=1
      critic_dirty="git-status-failed"
    elif [ "$critic_dir" = "$(cd "$ROOT" && pwd -P)" ]; then
      critic_dirty="$(printf '%s\n' "$critic_dirty" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
    fi
    # Base resolution reuses opencode-exec.sh's pattern (recorded base,
    # then origin/HEAD, then origin/dev, else main) against local refs
    # only -- no network/PR lookup. The recorded base is checked first
    # under both remote-tracking and local refs.
    base_name="$(git -C "$critic_dir" config --get "branch.opencode/$ticket.opencodeBase" 2>/dev/null || true)"
    if [ -n "$base_name" ]; then
      if git -C "$critic_dir" rev-parse --verify --quiet "refs/remotes/origin/$base_name^{commit}" >/dev/null 2>&1; then
        base_ref="refs/remotes/origin/$base_name"
      elif git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/$base_name^{commit}" >/dev/null 2>&1; then
        base_ref="refs/heads/$base_name"
      fi
    fi
    if [ -z "$base_ref" ]; then
      local _critic_head_ref="" _critic_cand=""
      _critic_head_ref="$(git -C "$critic_dir" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
      if [ -n "$_critic_head_ref" ]; then
        base_name="${_critic_head_ref#refs/remotes/origin/}"
      elif git -C "$critic_dir" rev-parse --verify --quiet refs/remotes/origin/dev >/dev/null 2>&1; then
        base_name="dev"
      else
        base_name="main"
      fi
      for _critic_cand in "refs/remotes/origin/$base_name" "refs/remotes/origin/dev" "refs/remotes/origin/main" "refs/heads/dev" "refs/heads/main" "refs/heads/master" "refs/remotes/origin/master"; do
        if git -C "$critic_dir" rev-parse --verify --quiet "${_critic_cand}^{commit}" >/dev/null 2>&1; then
          base_ref="$_critic_cand"; break
        fi
      done
    fi
    # Evidence is the ticket branch when the wrapper created one (it
    # survives the wrapper's post-run branch restore); else HEAD.
    if git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" >/dev/null 2>&1; then
      evidence="$(git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" 2>/dev/null || true)"
    else
      evidence="$(git -C "$critic_dir" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null || true)"
    fi
    if [ -n "$base_ref" ] && [ -n "$evidence" ]; then
      merge_base="$(git -C "$critic_dir" merge-base "$evidence" "$base_ref" 2>/dev/null || true)"
    fi
    if [ -z "$merge_base" ] || [ -z "$evidence" ]; then
      # Evidence cannot be established for an editing lane: fail closed.
      if [ -n "$critic_dirty" ]; then
        critic_reason="pump: critic finished without commit evidence for $ticket"
      else
        critic_reason="pump: critic empty patch for $ticket"
      fi
    elif [ "$evidence" = "$merge_base" ]; then
      if [ -z "$critic_dirty" ]; then
        critic_reason="pump: critic empty patch for $ticket"
      else
        critic_reason="pump: critic finished without commit evidence for $ticket"
      fi
    elif git -C "$critic_dir" diff --quiet "$merge_base" "$evidence" 2>/dev/null; then
      # Ancestry advanced but tree is unchanged (--allow-empty / revert).
      critic_reason="pump: critic empty patch for $ticket"
    fi
    # Tip-moved evidence: a reused opencode/<ticket> branch carrying old
    # commits passes the whole-history checks above on a no-op run. Require
    # this run to have moved the tip (absent->present counts).
    if [ -z "$critic_reason" ]; then
      local tip_after="ABSENT"
      tip_after="$(git -C "$critic_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" 2>/dev/null || true)"
      [ -n "$tip_after" ] || tip_after="ABSENT"
      if [ "$tip_after" = "$tip_before" ]; then
        critic_reason="pump: critic empty patch for $ticket (no new commits)"
      elif [ "$tip_before" != "ABSENT" ] && git -C "$critic_dir" diff --quiet "$tip_before" "$tip_after" 2>/dev/null; then
        # Tip moved but tree identical (--allow-empty on a reused branch):
        # whole-history vs base still shows the old commits, so require a
        # real tree change since the snapshot (ABSENT-before keeps above).
        critic_reason="pump: critic empty patch for $ticket (empty commit)"
      fi
    fi
    if [ -z "$critic_reason" ] && [ -n "$critic_dirty" ]; then
      critic_reason="pump: critic dirty tree after run for $ticket"
    fi
    # E1: the git-status-failed reason wins over every evidence-derived
    # reason above; the ticket blocks, never finishes.
    if [ "$critic_status_failed" = "1" ]; then
      critic_reason="pump: critic git-status-failed for $ticket (git status exit $critic_dirty_rc in $critic_dir)"
    fi
    if [ -n "$critic_reason" ]; then
      # Blocked row needs no sidecar: remove it so stale-sweep cannot read
      # done,0 as finished-success after an owner unblock. Unlike the
      # exec-fail path above, which keeps failed,N deliberately as crash
      # evidence, critic fail removes the sidecar.
      rm -f "$pidfile"
      bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "$critic_reason" >/dev/null
      case "$critic_reason" in
        *"git-status-failed"*) echo "queue-pump: critic git-status-failed for $ticket; blocked, continuing" >&2 ;;
        *"empty patch"*) echo "queue-pump: critic empty patch for $ticket; blocked, continuing" >&2 ;;
        *"dirty tree after run"*) echo "queue-pump: critic dirty tree after run for $ticket; blocked, continuing" >&2 ;;
        *) echo "queue-pump: critic finished without commit evidence for $ticket; blocked, continuing" >&2 ;;
      esac
      return 2
    fi
  fi

return 0
}

# v1 step 7 loop helpers (C4/E4/PF5). Semantics recorded in evidence:
#   review_rounds = review evaluations for the ticket in this finalize
#     (initial review + one per repair round; happy repair path = 2);
#   repair_rounds = BUILD repair dispatches (max 2; happy path = 1);
#   fallback_attempted=1 in <run-dir>/provider-fallback.txt is the
#     tried-once guard for the provider-fallback lane (per ticket-run);
#   local_only=1 in last-run = no-origin repo, done without PR/push.
_pf_run_dir() { printf '%s/runs/%s__%s' "$STATE" "$(queue_slug "$1")" "$2"; }

_pf_latest_review() { # <repo> <ticket> <dir> -> "<outcome> <evidence_class>": latest review-outcomes row matched by ticket AND branch head (repo identity via have_dir branch tip, else dispatch-outcomes repo+ticket head join); capture fallback only when no matching row exists
  local _row="" _cap="" _last="" _head="" _caphead=""
  _head="$(git -C "$3" rev-parse --verify --quiet "refs/heads/opencode/$2^{commit}" 2>/dev/null || true)"
  if [ -z "$_head" ]; then _head="$(awk -F'\t' -v t="$2" -v r="$1" 'NR>1 && $3==t && $5==r {h=$7} END {print h}' "$STATE/dispatch-outcomes.tsv" 2>/dev/null || true)"; fi
  if [ -n "$_head" ]; then
    _row="$(awk -F'\t' -v t="$2" -v h="$_head" 'NR>1 && $3==t && $4==h && $5!="" {o=$5; e=$8} END {if (o!="") print o" "e}' "$STATE/review-outcomes.tsv" 2>/dev/null || true)"
    if [ -n "$_row" ]; then printf '%s\n' "$_row"; return 0; fi
  fi
  _cap="$(_pf_run_dir "$1" "$2")/review-output.txt"
  if [ -r "$_cap" ]; then
    _last="$(awk '{sub(/\r$/,"")} NF {line=$0} END {print line}' "$_cap" 2>/dev/null || true)"
    _caphead="$(printf '%s' "$_last" | awk '{for (i=1;i<=NF;i++) if ($i ~ /^head=/) {sub(/^head=/,"",$i); print $i}}' 2>/dev/null || true)"
    if [ -n "$_head" ] && [ -n "$_caphead" ] && [ "$_caphead" != "$_head" ]; then printf 'missing -\n'; return 0; fi
    case "$_last" in
      'SABO_RESULT status=approved') printf 'ok wrapper-bound\n'; return 0 ;; # C5 new format (head bound by wrapper row/dispatch)
      'SABO_RESULT status=rejected') printf 'rejected wrapper-bound\n'; return 0 ;;
      'SABO_RESULT status=approved head='*) printf 'ok marker\n'; return 0 ;; # legacy read-only
      'SABO_RESULT status=rejected head='*) printf 'rejected marker\n'; return 0 ;;
      'SABO_RESULT '*) printf 'unverified malformed\n'; return 0 ;;
    esac
  fi
  printf 'missing -\n'
}

_pf_block_unverified() { # <repo> <ticket> <dir> <evidence> <rounds> <repair> <pidfile>: mechanic-loss block (MUST2, never fallback/repair)
  _pf_evidence "$1" "$2" "review_mechanic_loss=1 outcome=unverified evidence=$4 review_rounds=$5 repair_rounds=$6"
  _pf_block "$1" "$2" "pump: review outcome unverified for $2 (mechanic loss evidence=$4); queue not done" "$7"
}

_pf_findings() { # <capture>: Must/Should sections, SABO_* marker lines stripped (fallback: non-marker tail)
  local _cap="$1" _out=""
  if [ ! -r "$_cap" ]; then printf '(no review capture at %s)\n' "$_cap"; return 0; fi
  _out="$(awk '/^SABO_/ {next} {low=tolower($0); if (low ~ /(must|should)([^a-z]|$)/) {insec=1; print; next} if (insec && $0 ~ /^#/) insec=0; if (insec) print}' "$_cap" 2>/dev/null || true)"
  if [ -z "$_out" ]; then _out="$(grep -v '^SABO_' "$_cap" 2>/dev/null | tail -n 50 || true)"; fi
  [ -n "$_out" ] || _out="(empty review findings in $_cap)"
  printf '%s\n' "$_out"
}

_pf_evidence() { # <repo> <ticket> <line>: append to finalize-evidence.txt + last-run.txt (per-run dir)
  local _rd=""
  _rd="$(_pf_run_dir "$1" "$2")"; mkdir -p "$_rd" 2>/dev/null || true
  printf '%s\n' "$3" >>"$_rd/finalize-evidence.txt" 2>/dev/null || true
  printf '%s\n' "$3" >>"$_rd/last-run.txt" 2>/dev/null || true
}

_pf_dispatch() { # <lane> <ticket> <dir> <task-class> <brief-text>: subprocess opencode-exec (all wrapper gates re-run: session/verify/C2/commit)
  local _rc=0
  if [ -n "${PUMP_LOCK_FD:-}" ]; then
    bash "$EXEC_BIN" --lane "$1" --ticket "$2" --dir "$3" --task-class "$4" -- "$5" {PUMP_LOCK_FD}>&- || _rc=$?
  else
    bash "$EXEC_BIN" --lane "$1" --ticket "$2" --dir "$3" --task-class "$4" -- "$5" || _rc=$?
  fi
  return "$_rc"
}

_pf_block() { # <repo> <ticket> <reason> <pidfile>: critic-style block (sidecar removed, queue blocked not done)
  rm -f "$4"
  bash "$QUEUE_BIN" block --repo "$1" --ticket "$2" --reason "$3" >/dev/null
  echo "queue-pump: $3; blocked, continuing" >&2
}

_pf_local_evidence() { # <repo> <ticket> <dir>: PF5 done-state evidence (pump creates no PRs; no-origin -> no PR url by design)
  if git -C "$3" remote get-url origin >/dev/null 2>&1; then return 0; fi
  _pf_evidence "$1" "$2" "local_only=1 result=local commit only"
}

review_repair_loop() { # C4 (v1 step 7): review-lane finalize hook. rc0 proceed-to-done (approved/legacy), rc2 blocked-not-done. Uses caller locals repo/ticket/lane/have_dir/pidfile.
  case "$lane" in review|review-fallback) ;; *) return 0 ;; esac
  local _repo="$repo" _ticket="$ticket" _lane="$lane" _dir="$have_dir" _pid="$pidfile"
  local _latest="" _outcome="" _ev="" _rounds=1 _repair=0 _rc=0 _findings="" _brief="" _rebrief="" _bp="" _cap=""
  _latest="$(_pf_latest_review "$_repo" "$_ticket" "$_dir")"; _outcome="${_latest%% *}"; _ev="${_latest#* }"
  if [ "$_outcome" = "unverified" ]; then
    _pf_block_unverified "$_repo" "$_ticket" "$_dir" "$_ev" "$_rounds" 0 "$_pid"
    return 2
  fi
  [ "$_outcome" = "rejected" ] || return 0
  while [ "$_outcome" = "rejected" ]; do
    if [ "$_repair" -ge 2 ]; then
      _pf_evidence "$_repo" "$_ticket" "outcome=rejected review_rounds=$_rounds repair_rounds=$_repair"
      _pf_block "$_repo" "$_ticket" "pump: review rejected after $_repair repair rounds for $_ticket review_rounds=$_rounds repair_rounds=$_repair; queue not done" "$_pid"
      return 2
    fi
    _cap="$(_pf_run_dir "$_repo" "$_ticket")/review-output.txt"
    _findings="$(_pf_findings "$_cap")"
    _bp="$(brief_of "$_repo" "$_ticket" 2>/dev/null || true)"
    _repair=$((_repair + 1))
    _pf_evidence "$_repo" "$_ticket" "review_rounds=$_rounds repair_rounds=$_repair phase=repair-dispatch"
    _brief="$(printf 'Review repair round %s for ticket %s. Address every finding below (Must first), then stop.\n\nFindings from the rejected review:\n%s\n\nOriginal task pointer: %s\nOriginal task context is in the queue brief at that path; fix the reviewed branch opencode/%s.' "$_repair" "$_ticket" "$_findings" "${_bp:-queue brief for $_ticket}" "$_ticket")"
    _rc=0; _pf_dispatch build "$_ticket" "$_dir" fix "$_brief" || _rc=$?
    if [ "$_rc" -ne 0 ]; then
      _pf_evidence "$_repo" "$_ticket" "outcome=repair-failed rc=$_rc review_rounds=$_rounds repair_rounds=$_repair"
      _pf_block "$_repo" "$_ticket" "pump: review repair build failed rc=$_rc for $_ticket review_rounds=$_rounds repair_rounds=$_repair; queue not done" "$_pid"
      return 2
    fi
    if [ -n "$_bp" ] && [ -r "$_bp" ]; then _rebrief="$(cat "$_bp")"; else _rebrief="$(printf 'Scope: %s opencode/%s\nRe-review ticket %s after repair round %s.' "$_repo" "$_ticket" "$_ticket" "$_repair")"; fi
    if git -C "$_dir" rev-parse --verify --quiet "refs/heads/opencode/$_ticket^{commit}" >/dev/null 2>&1; then git -C "$_dir" checkout -q "opencode/$_ticket" >/dev/null 2>&1 || true; fi # C5: re-review reads the reviewed tree
    _rc=0; _pf_dispatch "$_lane" "$_ticket" "$_dir" review "$_rebrief" || _rc=$?
    _rounds=$((_rounds + 1))
    _latest="$(_pf_latest_review "$_repo" "$_ticket" "$_dir")"; _outcome="${_latest%% *}"; _ev="${_latest#* }"
    if [ "$_outcome" = "unverified" ]; then # MUST2: classify BEFORE the rc check (unverified re-review exits 1 by design)
      _pf_block_unverified "$_repo" "$_ticket" "$_dir" "$_ev" "$_rounds" "$_repair" "$_pid"
      return 2
    fi
    if [ "$_rc" -ne 0 ]; then
      _pf_evidence "$_repo" "$_ticket" "outcome=re-review-failed rc=$_rc review_rounds=$_rounds repair_rounds=$_repair"
      _pf_block "$_repo" "$_ticket" "pump: re-review failed rc=$_rc for $_ticket review_rounds=$_rounds repair_rounds=$_repair; queue not done" "$_pid"
      return 2
    fi
  done
  _pf_evidence "$_repo" "$_ticket" "outcome=approved review_rounds=$_rounds repair_rounds=$_repair"
  return 0
}

_pf_provider_match() { # <repo> <ticket> <lane>: rc0 iff the LAST 50 lines of the STDERR capture (spawn-output.err, all lanes incl. review) match the provider/transport signature. Stdout/transcripts/session logs/brief prose are never scanned (SHOULD4: prose false-positives on nonzero business failures).
  local _rd="" _f="" _pat='provider[[:space:][:punct:]]{0,4}(error|unavailable|failed|failure)|rate[ _-]?limit|overloaded|too many requests|(http|status|code)[^0-9]{0,4}(429|502|503|529)([^0-9]|$)|connection (reset|refused|timed out|closed|error)|service unavailable|temporarily unavailable|upstream (error|unavailable)|network (error|unreachable)|api connection|timed out'
  _rd="$(_pf_run_dir "$1" "$2")"
  _f="$_rd/spawn-output.err"
  [ -f "$_f" ] || return 1
  tail -n 50 "$_f" 2>/dev/null | grep -qiE "$_pat"
}

_pf_base_tip() { # <dir> <ticket>: tip of the recorded base (branch.opencode/<ticket>.opencodeBase, set by exec-sync) else the resolved base exec-sync would use (origin/HEAD -> origin/dev -> local dev/main/master); empty when unresolvable
  local _b="" _tip="" _ref="" _hb=""
  _b="$(git -C "$1" config --get "branch.opencode/$2.opencodeBase" 2>/dev/null || true)"
  if [ -n "$_b" ]; then
    for _ref in "refs/remotes/origin/$_b" "refs/heads/$_b"; do
      _tip="$(git -C "$1" rev-parse --verify --quiet "${_ref}^{commit}" 2>/dev/null || true)"
      [ -n "$_tip" ] && { printf '%s\n' "$_tip"; return 0; }
    done
    return 0
  fi
  _hb="$(git -C "$1" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$_hb" ]; then
    _b="${_hb#refs/remotes/origin/}"
    for _ref in "refs/remotes/origin/$_b" "refs/heads/$_b"; do
      _tip="$(git -C "$1" rev-parse --verify --quiet "${_ref}^{commit}" 2>/dev/null || true)"
      [ -n "$_tip" ] && { printf '%s\n' "$_tip"; return 0; }
    done
  fi
  for _ref in refs/remotes/origin/dev refs/heads/dev refs/heads/main refs/heads/master refs/remotes/origin/main refs/remotes/origin/master; do
    _tip="$(git -C "$1" rev-parse --verify --quiet "${_ref}^{commit}" 2>/dev/null || true)"
    [ -n "$_tip" ] && { printf '%s\n' "$_tip"; return 0; }
  done
  return 0
}

# Guarded restore (v1s7 fix MUST1/MUST2): restored work is committed ONLY
# through scripted_commit_push itself (same path-name/junk refusal, staged
# brief-secrets scan and gitleaks range scan as every wrapper commit — no
# reimplementation). Exempt-aware at the platform root: ATTENTION.md /
# RISK-LOG.md dirt is ignored by the clean check, excluded from cleanup
# resets, and swept by scripted-commit's own platform exemption.
if [ -r "$ROOT/scripts/scripted-commit.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/scripts/scripted-commit.sh"
fi
_pf_is_platform() { [ "$(cd "$1" 2>/dev/null && pwd -P)" = "$(cd "$ROOT" 2>/dev/null && pwd -P)" ]; }
_pf_effective_dirty() { # <dir>: porcelain minus platform-exempt paths (platform root only); NONZERO rc on git-status failure (dirty/UNKNOWN, fail-closed E1 — never reads as clean)
  local _out="" _rc=0
  _out="$(git -C "$1" status --porcelain 2>/dev/null)" || _rc=$?
  [ "$_rc" -eq 0 ] || return "$_rc"
  if _pf_is_platform "$1"; then _out="$(printf '%s\n' "$_out" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"; fi
  printf '%s' "$_out"; return 0
}
_pf_restore_cleanup() { # <dir> [pre-restore-tip] [pre-restore-branch]: undo a failed/blocked/empty restore (incl. unwinding a range-blocked restore commit via --soft so NOTHING is committed), exempt-aware (never touches ATTENTION/RISK-LOG at the platform root; stash preserved); finally checks the pre-restore branch back out (success path keeps the ticket branch for the fallback sync)
  if [ -n "${2:-}" ]; then git -C "$1" reset --soft -q "$2" >/dev/null 2>&1 || true; fi
  if _pf_is_platform "$1"; then
    git -C "$1" reset --hard -q HEAD -- . ':!ATTENTION.md' ':!RISK-LOG.md' >/dev/null 2>&1 || true
    git -C "$1" clean -fd -q -e ATTENTION.md -e RISK-LOG.md >/dev/null 2>&1 || true
  else
    git -C "$1" reset --hard -q HEAD >/dev/null 2>&1 || true
    git -C "$1" clean -fd -q >/dev/null 2>&1 || true
  fi
  if [ -n "${3:-}" ] && [ "$(git -C "$1" branch --show-current 2>/dev/null || true)" != "$3" ]; then git -C "$1" checkout -q "$3" >/dev/null 2>&1 || true; fi
}
_pf_resolve_dirty_finish() { # <repo> <ticket> <dir> <stash-ref>: mark wrapper dirty-finish artifacts resolved after a successful restore (ledger resolution row + ticket-file marker + ticket.sh close when findable; stash itself kept)
  local _repo="$1" _ticket="$2" _dir="$3" _ref="$4" _f="" _tid="" _ts=""
  _ts="$(date +%s)"
  if [ ! -f "$STATE/dirty-finishes.tsv" ]; then printf 'ts_epoch\tts_iso\tticket\tdir\tbranch\tstash_ref\tdirty_files\texec_rc\n' >"$STATE/dirty-finishes.tsv" 2>/dev/null || true; fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t0\trestored:%s\n' "$_ts" "$(date -u +%FT%TZ)" "$_ticket" "$_dir" "opencode/$_ticket" "$_ref" "$_ref" >>"$STATE/dirty-finishes.tsv" 2>/dev/null || true
  _f="$STATE/tickets/$(queue_slug "$_repo")__$_ticket-dirty-finish.md"
  if [ -f "$_f" ]; then printf '\nResolved: provider-fallback restore committed stash %s (%s)\n' "$_ref" "$(date -u +%FT%TZ)" >>"$_f" 2>/dev/null || true; fi
  if [ -x "$ROOT/scripts/ticket.sh" ]; then
    _tid="$(bash "$ROOT/scripts/ticket.sh" list 2>/dev/null | awk -F'\t' -v s="dirty-finish ticket=$_ticket stash=$_ref" '$6==s && $3!="closed" {print $1; exit}' || true)"
    if [ -n "$_tid" ]; then bash "$ROOT/scripts/ticket.sh" close "$_tid" >/dev/null 2>&1 || true; fi
  fi
}
_pf_restore_branch_back() { # <dir> <branch>: best-effort checkout of the pre-restore branch (no-op when already there/unknown)
  if [ -n "${2:-}" ] && [ "$(git -C "$1" branch --show-current 2>/dev/null || true)" != "$2" ]; then git -C "$1" checkout -q "$2" >/dev/null 2>&1 || true; fi
}
_pf_restore_stash() { # <dir> <ticket> <stash-ref>: apply stash onto the ticket branch, commit via scripted_commit_push gates. rc0 restored (committed, stays on ticket branch); rc2 BLOCKED (_pf_restore_class: status-failed|secret-path|junk-path|credential|credential-range|gate-error — nothing committed, pre-restore branch checked back out, stash preserved, caller must NOT dispatch fallback); rc1 failed/none/empty (same branch-back + exempt-aware cleanup). Caller records the ref/class.
  local _dir="$1" _tk="$2" _ref="$3" _err="" _rc=0 _pre_tip="" _pre_branch="" _dout="" _drc=0
  _pf_restore_class=""
  case "$_ref" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#_ref}" -eq 40 ] || return 1
  git -C "$_dir" rev-parse --verify --quiet "${_ref}^{commit}" >/dev/null 2>&1 || return 1
  _dout="$(_pf_effective_dirty "$_dir")" || _drc=$? # MUST1: failed status = dirty/UNKNOWN — refuse before any checkout/apply/cleanup
  if [ "$_drc" -ne 0 ]; then _pf_restore_class="status-failed"; return 2; fi
  [ -z "$_dout" ] || return 1
  _pre_branch="$(git -C "$_dir" branch --show-current 2>/dev/null || true)"
  git -C "$_dir" checkout -q "opencode/$_tk" >/dev/null 2>&1 || { _pf_restore_branch_back "$_dir" "$_pre_branch"; return 1; }
  _pre_tip="$(git -C "$_dir" rev-parse HEAD 2>/dev/null || true)"
  if ! git -C "$_dir" stash apply "$_ref" >/dev/null 2>&1; then _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; return 1; fi
  if ! declare -F scripted_commit_push >/dev/null 2>&1; then _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; _pf_restore_class="gate-error"; return 2; fi
  _err="$(mktemp "${TMPDIR:-/tmp}/pf-restore.XXXXXX" 2>/dev/null || true)"
  if [ -z "$_err" ]; then _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; _pf_restore_class="gate-error"; return 2; fi
  scripted_commit_push "$_dir" "opencode/$_tk" "$_tk" "sabo dispatch: restore provider-fallback partial work for $_tk (stash $_ref)" >/dev/null 2>"$_err" || _rc=$?
  cat "$_err" >&2 2>/dev/null || true
  if [ "$_rc" = "24" ] && grep -qF "git commit failed" "$_err" 2>/dev/null; then # identity missing in pump env: retry once with sabo identity
    _rc=0
    GIT_AUTHOR_NAME="sabo-fallback" GIT_AUTHOR_EMAIL="sabo-fallback@localhost" GIT_COMMITTER_NAME="sabo-fallback" GIT_COMMITTER_EMAIL="sabo-fallback@localhost" \
      scripted_commit_push "$_dir" "opencode/$_tk" "$_tk" "sabo dispatch: restore provider-fallback partial work for $_tk (stash $_ref)" >/dev/null 2>>"$_err" || _rc=$?
    cat "$_err" >&2 2>/dev/null || true
  fi
  case "$_rc" in
    0|23) rm -f "$_err"; return 0 ;; # 23: commit exists locally (push failed) — restored work present for the fallback
    10) rm -f "$_err"; _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; return 1 ;; # nothing to restore
    21)
      if grep -qF "BLOCKED-JUNK-PATH" "$_err" 2>/dev/null; then _pf_restore_class="junk-path";
      elif grep -qF "credential-blocked path" "$_err" 2>/dev/null; then _pf_restore_class="secret-path";
      elif grep -qF "credential range scan" "$_err" 2>/dev/null; then _pf_restore_class="credential-range";
      else _pf_restore_class="credential"; fi
      rm -f "$_err"; _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; return 2 ;;
    24) rm -f "$_err"; _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; _pf_restore_class="gate-error"; return 2 ;;
    *) rm -f "$_err"; _pf_restore_cleanup "$_dir" "$_pre_tip" "$_pre_branch"; return 1 ;;
  esac
}

provider_fallback_once() { # <exec_code>: E4/F27 (v1 step 7). rc0 fallback succeeded (outcome wins, caller falls through), rc2 handled-blocked, rc1 ineligible (legacy block). Uses caller locals repo/ticket/lane/have_dir/tip_before/pidfile.
  local _code="$1" _rd="" _fb="" _tclass="" _brief="" _bp="" _af="" _stash="none" _stash_src="none" _dirty="" _dirty_rc=0 _rc=0 _tip_now="ABSENT" _wref="" _latest="" _restored=""
  case "$lane" in ''|*-fallback|smoke) return 1 ;; esac
  _fb="${lane}-fallback"
  [ -f "$ROOT/opencode/models/$_fb.json" ] || return 1
  case "$lane" in review|review-fallback)
    _latest="$(_pf_latest_review "$repo" "$ticket" "$have_dir")"
    if [ "${_latest%% *}" = "unverified" ]; then _pf_block_unverified "$repo" "$ticket" "$have_dir" "${_latest#* }" 1 0 "$pidfile"; return 2; fi ;;
  esac
  _rd="$(_pf_run_dir "$repo" "$ticket")"
  if [ -f "$_rd/provider-fallback.txt" ] && grep -q '^fallback_attempted=1' "$_rd/provider-fallback.txt" 2>/dev/null; then return 1; fi
  _tip_now="$(git -C "$have_dir" rev-parse --verify --quiet "refs/heads/opencode/$ticket^{commit}" 2>/dev/null || true)"; [ -n "$_tip_now" ] || _tip_now="ABSENT"
  if [ "$tip_before" = "ABSENT" ]; then
    # Branch created at spawn sits AT the base tip: no agent commits iff
    # tip is absent or equals the recorded/resolved base tip (SHOULD6).
    if [ "$_tip_now" != "ABSENT" ]; then
      local _base_tip=""
      _base_tip="$(_pf_base_tip "$have_dir" "$ticket")"
      [ -n "$_base_tip" ] && [ "$_base_tip" = "$_tip_now" ] || return 1 # agent commits on a fresh branch: business outcome, never fallback
    fi
  else
    [ "$_tip_now" = "$tip_before" ] || return 1 # agent commits produced: business outcome, never fallback
  fi
  if grep -qE '^verify=(fail|blocked|unverified)' "$_rd/last-run.txt" 2>/dev/null; then return 1; fi # verify/business failure, never fallback
  _pf_provider_match "$repo" "$ticket" "$lane" || return 1
  # Partial-work stash (MUST4): prefer the wrapper finalize's own
  # sabo-dirty-finish stash recorded in this run's last-run.txt
  # (dirty_finish_stash=, exec-outcome) when its ref still resolves to a
  # commit; otherwise preserve a still-dirty tree (stub-bypass path) via
  # the same stash mechanics. Never lose tree state either way.
  _wref="$(grep '^dirty_finish_stash=' "$_rd/last-run.txt" 2>/dev/null | tail -n 1 | cut -d= -f2 || true)"
  if [ -n "$_wref" ] && git -C "$have_dir" rev-parse --verify --quiet "${_wref}^{commit}" >/dev/null 2>&1; then
    _stash="$_wref"; _stash_src="wrapper-dirty-finish"
  else
    _dirty_rc=0; _dirty="$(git -C "$have_dir" status --porcelain 2>/dev/null)" || _dirty_rc=$?
    if [ "$_dirty_rc" -ne 0 ]; then # MUST1: unknown tree state — refuse before any checkout/apply/cleanup, stash+work preserved
      mkdir -p "$_rd" 2>/dev/null || true
      printf 'fallback_attempted=1 fallback_lane=%s exec_rc=%s stash=none stash_source=none signature=provider-transport\nrestored_stash=blocked:status-failed\n' "$_fb" "$_code" >"$_rd/provider-fallback.txt"
      _pf_evidence "$repo" "$ticket" "fallback_stash_restored=blocked:status-failed stash_source=none"
      bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: provider fallback restore blocked (status-failed) for $ticket; git status failed, fallback not dispatched" >/dev/null
      echo "queue-pump: provider fallback restore BLOCKED (status-failed) for $ticket; blocked, tree preserved, continuing" >&2
      return 2
    fi
    if [ -n "$_dirty" ]; then
      if [ "$have_dir" = "$(cd "$ROOT" && pwd -P)" ]; then
        git -C "$have_dir" stash push --include-untracked -m "sabo provider-fallback ticket=$ticket ts=$(date +%s)" -- ':!ATTENTION.md' ':!RISK-LOG.md' >/dev/null 2>&1 || _rc=$?
      else
        git -C "$have_dir" stash push --include-untracked -m "sabo provider-fallback ticket=$ticket ts=$(date +%s)" >/dev/null 2>&1 || _rc=$?
      fi
      if [ "$_rc" -ne 0 ]; then
        bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: provider fallback stash failed for $ticket (exec rc $_code); partial work preserved dirty, fallback not dispatched" >/dev/null
        echo "queue-pump: provider fallback stash FAILED for $ticket; blocked, tree preserved, continuing" >&2
        return 2
      fi
      _stash="$(git -C "$have_dir" rev-parse 'stash@{0}' 2>/dev/null || true)"; [ -n "$_stash" ] || _stash="unknown"
      _stash_src="pump-stash"
    fi
  fi
  mkdir -p "$_rd" 2>/dev/null || true
  printf 'fallback_attempted=1 fallback_lane=%s exec_rc=%s stash=%s stash_source=%s signature=provider-transport\n' "$_fb" "$_code" "$_stash" "$_stash_src" >"$_rd/provider-fallback.txt"
  _pf_evidence "$repo" "$ticket" "fallback_attempted=1 fallback_lane=$_fb exec_rc=$_code stash=$_stash stash_source=$_stash_src signature=provider-transport"
  # Restore partial work into the fallback checkout BEFORE spawn (commit
  # on the ticket branch = starting state for the fallback wrapper).
  _restored="none"
  if [ "$_stash" != "none" ] && [ "$_stash" != "unknown" ]; then
    local _r_rc=0
    _pf_restore_stash "$have_dir" "$ticket" "$_stash" || _r_rc=$?
    if [ "$_r_rc" -eq 2 ]; then # gate hit: commit nothing, stash preserved, NO fallback dispatch on forbidden content
      _restored="blocked:${_pf_restore_class:-gate-error}"
      printf 'restored_stash=%s\n' "$_restored" >>"$_rd/provider-fallback.txt"
      _pf_evidence "$repo" "$ticket" "fallback_stash_restored=$_restored stash_source=$_stash_src"
      bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: provider fallback restore blocked (${_pf_restore_class:-gate-error}) for $ticket; stash $_stash preserved, fallback not dispatched" >/dev/null
      echo "queue-pump: provider fallback restore BLOCKED (${_pf_restore_class:-gate-error}) for $ticket; blocked, stash preserved, continuing" >&2
      return 2
    elif [ "$_r_rc" -eq 0 ]; then
      _restored="$_stash"
      if [ "$_stash_src" = "wrapper-dirty-finish" ]; then _pf_resolve_dirty_finish "$repo" "$ticket" "$have_dir" "$_stash"; fi
    else
      _restored="failed:$_stash"
    fi
    printf 'restored_stash=%s\n' "$_restored" >>"$_rd/provider-fallback.txt"
    _pf_evidence "$repo" "$ticket" "fallback_stash_restored=$_restored stash_source=$_stash_src"
  fi
  _af="$STATE/queue/$(queue_slug "$repo")__$ticket.args"
  if [ -f "$_af" ]; then _tclass="$(awk 'prev=="--task-class" {print; exit} {prev=$0}' "$_af" 2>/dev/null || true)"; fi
  case "$_tclass" in ''|*[!A-Za-z-]*) _tclass="fix" ;; esac
  _bp="$(brief_of "$repo" "$ticket" 2>/dev/null || true)"
  if [ -n "$_bp" ] && [ -r "$_bp" ]; then _brief="$(cat "$_bp")"; else _brief="Provider-fallback retry for ticket $ticket (original lane $lane failed exec rc $_code with a provider/transport signature; partial work stash=$_stash)."; fi
  _rc=0; _pf_dispatch "$_fb" "$ticket" "$have_dir" "$_tclass" "$_brief" || _rc=$?
  if [ "$_rc" -ne 0 ]; then
    printf 'fallback_outcome=failed rc=%s\n' "$_rc" >>"$_rd/provider-fallback.txt"
    _pf_evidence "$repo" "$ticket" "fallback_outcome=failed fallback_lane=$_fb rc=$_rc"
    bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: provider fallback $_fb failed rc=$_rc for $ticket (exec rc $_code); queue not done" >/dev/null
    echo "queue-pump: provider fallback $_fb failed for $ticket (rc $_rc, exec rc $_code); blocked, continuing" >&2
    return 2
  fi
  printf 'fallback_outcome=ok\n' >>"$_rd/provider-fallback.txt"
  _pf_evidence "$repo" "$ticket" "fallback_outcome=ok fallback_lane=$_fb"
  echo "queue-pump: provider fallback $_fb succeeded for $ticket; fallback outcome wins" >&2
  return 0
}

run_one_finalize() { # <exec_code> -> 0 done, 2 continue loop (PREP_* restored by caller)
  local exec_code="${1:-0}" repo="$PREP_REPO" ticket="$PREP_TICKET" lane="$PREP_LANE"
  local have_dir="$PREP_HAVE_DIR" tip_before="$PREP_TIP_BEFORE" pidfile="$PREP_PIDFILE"
  local JOB_ID="$PREP_JOB_ID" exec_pid="$PREP_EXEC_PID" start_ts="$PREP_START_TS"

  # Outcome marker BEFORE clearing the job slot: normally the supervisor
  # already wrote it (executor pid, atomic). Only when it died before
  # writing does the pump write the fallback, preserving the sidecar's
  # recorded pid/start/job identity.
  _marker_now="$(cut -f4 "$pidfile" 2>/dev/null || true)"
  if [ -z "$_marker_now" ]; then
    local _cp="" _cs="" _cj="" _cm=""
    IFS=$'\t' read -r _cp _cs _cj _cm <"$pidfile" || true
    [ -n "$_cp" ] || _cp="$exec_pid"
    [ -n "$_cs" ] || _cs="$start_ts"
    [ -n "$_cj" ] || _cj="$JOB_ID"
    if [ "$exec_code" -eq 0 ]; then
      write_sidecar_marker "$pidfile" "$_cp" "$_cs" "$_cj" "done,0"
    else
      write_sidecar_marker "$pidfile" "$_cp" "$_cs" "$_cj" "failed,$exec_code"
    fi
  fi

  # stop-local runs ONCE in main after the final barrier (R2), not here.

  if [ "$exec_code" -ne 0 ]; then
    # MUST2: review lanes classify the latest review outcome FIRST —
    # unverified (real wrapper exits 1) is a mechanic loss: block with
    # evidence, never provider-fallback, never the repair loop.
    case "$lane" in review|review-fallback)
      local _uv_latest=""
      _uv_latest="$(_pf_latest_review "$repo" "$ticket" "$have_dir")"
      if [ "${_uv_latest%% *}" = "unverified" ]; then
        _pf_block_unverified "$repo" "$ticket" "$have_dir" "${_uv_latest#* }" 1 0 "$pidfile"
        return 2
      fi ;;
    esac
    local _fb_rc=0
    provider_fallback_once "$exec_code" || _fb_rc=$?
    if [ "$_fb_rc" -eq 0 ]; then
      exec_code=0 # E4: fallback outcome wins; fall through to critic + done below
    elif [ "$_fb_rc" -eq 2 ]; then
      return 2 # fallback already blocked the ticket (failed/stash-failed)
    else
      # Sidecar kept with the recorded failure: crash evidence for stale-sweep.
      bash "$QUEUE_BIN" block --repo "$repo" --ticket "$ticket" --reason "pump: exec exited $exec_code" >/dev/null
      echo "queue-pump: exec failed for $ticket (exit $exec_code); blocked, continuing" >&2
      return 2
    fi
  fi

  _critic_rc=0
  critic_verdict || _critic_rc=$?
  [ "$_critic_rc" -eq 2 ] && return 2
  local _loop_rc=0
  review_repair_loop || _loop_rc=$?
  [ "$_loop_rc" -eq 2 ] && return 2
  _pf_local_evidence "$repo" "$ticket" "$have_dir"
  bash "$QUEUE_BIN" finish --repo "$repo" --ticket "$ticket" >/dev/null
  rm -f "$pidfile"
  echo "queue-pump: done repo=$repo ticket=$ticket"
  return 0
}
