#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2154 # _dispatch_head/_dispatch_outcomes_file assigned in entry (by design, seam-splits S3)
# exec-outcome.sh - post-run evidence + finish helpers extracted from opencode-exec.sh (seam-splits S3). Function bodies verbatim from entry (S1 phase functions move whole, incl header comment + return 0).
# Sourced only by opencode-exec.sh: function definitions, no exec side effects.
#
# Globals contract:
#   Read: STATE_ROOT, STATE, TICKET, LANE, MODEL, AGENT, REAL_DIR, ROOT, REPO_LOG, BRANCH, BASE, START_BRANCH, EFFECTIVE_SESSION_ID, MODEL_STATE, REVIEW_CAPTURE_FILE, REVIEW_PRE_MAX, REVIEW_WIN_START, REVIEW_WIN_END, rc, _dispatch_head, _dispatch_outcomes_file, _outcome_sha, RESTORE_BRANCH, _restored_current, _restored_dirty, _dirty_status_rc, _credential_blocked, _scripted_exit; env OPENCODE_EXEC_TICKET_BIN (dirty_finish_ticket).
#   Written: rc (record_review_verdict failure promotion), _outcome_sha, _marker_line/_marker_class/_verdict/_verdict_head/_row_outcome/_outcome_file/_capture_file (scratch), _review_checker/_review_rc/_receipt_bin/_receipt_rc (scratch), _credential_blocked, _blocked_ref, _scripted_exit, _sc_err/_sc_out/_sc_rc, _pre_rc/_pre_dirty (scratch), RESTORE_BRANCH, _restored_current, _restored_dirty, _dirty_status_rc, _restore_rc, _final_rc, _stash_rc, _df_ts/_df_iso/_df_files/_df_ledger (scratch), _stash_ref/_blocked_paths (dirty_finish_ticket scratch). Function locals (not globals): dirty_finish_ticket _tok/_summary/_action/_t_rc/_t_out, dirty_finish_ticket_file _f, write_dispatch_outcome _orc. No `local` for cross-function state (entry globals map).
#   FDs touched: none directly; ledger_append_locked acquires/releases the dispatch-log flock internally (record_review_verdict/write_dispatch_outcome appends, dirty-finish ledger append in finalize_run).
#   External commands: git (rev-parse/status/diff/checkout/branch/stash/log), awk, grep, sed (dirty_finish_ticket path trim), date, cat, mkdir, tr, paste, mktemp, rm, printf; sourced fns scripted_commit_push + scripted_commit_message_of (scripted-commit.sh), ledger_append_locked (ledger-lib.sh), queue_slug (queue-lib.sh), dirty_lines (exec-sync.sh); external scripts check-review-model.sh + delivery-receipt.sh via bash; ticket.py via bash "$_bin" (OPENCODE_EXEC_TICKET_BIN seam or $ROOT/scripts/ticket.sh).

# record_review_verdict: marker parse + outcome append (globals: rc _outcome_sha _marker_class)
record_review_verdict() {
# Outcome-bound review evidence (audit-p0 G1, P0-1/P0-6; S2 marker):
# after the S1 integrity check above, a review-lane run
# (lane review|review-fallback, agent plan) must end its captured output
# with exactly `SABO_RESULT status=approved|rejected head=<40hex>` as the
# LAST non-empty line, head bound to the dispatch-dir HEAD at completion
# (captured BEFORE branch restore, which would move HEAD).
# approved+match+rc0 -> 'ok' row (col value unchanged for pr-gate
# back-compat); rejected+match+rc0 -> 'rejected' row, dispatch rc stays
# 0 with a WARN; both carry evidence_class=marker (ADR-016, 8th col).
# Missing/malformed/not-last marker, head mismatch, SABO_FILES block
# defects (P2-3 classes below), or rc!=0 ->
# 'unverified' row with evidence_class in {missing,malformed,mismatch,
# rc-nonzero,files-missing,files-count,files-mismatch} (rc-nonzero
# whenever child rc!=0 regardless of marker;
# unreadable capture folds into missing), FAIL on stderr naming the
# class (capture content never echoed), rc 0 becomes 1 (nonzero rc
# preserved). Latest row wins in pr-gate: an unverified row revokes an
# earlier ok for the same ticket+head (ADR-016).
# Build/other lanes write nothing here. Append failure only warns: the
# review already happened, so it must never mask rc.
case "$LANE" in
  review|review-fallback)
    _outcome_sha="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
    _outcome_file="$STATE_ROOT/review-outcomes.tsv"
    _capture_file="${REVIEW_CAPTURE_FILE-$STATE/review-output.txt}"
    _marker_line=""
    if [ -r "$_capture_file" ]; then
      _marker_line="$(awk '{sub(/\r$/,"")} NF { line=$0 } END { print line }' "$_capture_file" 2>/dev/null || true)"
    fi
    _marker_line="${_marker_line%$'\r'}"
    _verdict=""; _verdict_head=""
    if [[ "$_marker_line" =~ ^SABO_RESULT\ status=(approved|rejected)\ head=([0-9a-f]{40})$ ]]; then
      _verdict="${BASH_REMATCH[1]}"
      _verdict_head="${BASH_REMATCH[2]}"
    fi
    _marker_class=""
    if [ -n "$_verdict" ]; then
      if [ "$_verdict_head" != "$_outcome_sha" ]; then
        _marker_class="mismatch"
      elif [ "$rc" -ne 0 ]; then
        _marker_class="rc-nonzero"
      fi
    elif [[ "$_marker_line" == SABO_RESULT\ * ]] || { [ -r "$_capture_file" ] && grep -qF 'SABO_RESULT ' "$_capture_file" 2>/dev/null; }; then
      _marker_class="malformed"
    else
      _marker_class="missing"
    fi
    # ADR-016: nonzero child rc is its own evidence class regardless of
    # marker content (a crashed reviewer proves nothing about the head).
    if [ "$rc" -ne 0 ]; then
      _marker_class="rc-nonzero"
    fi
    # SABO_FILES structured verdict (P2-3, C3): only after marker
    # shape+head+rc precedence above resolved clean (rc-nonzero,
    # malformed, missing, head-mismatch keep precedence). Grammar,
    # strict: the LAST 'SABO_FILES <n>' header before the marker
    # (last non-empty capture line); between header and marker only
    # blank lines and exactly n 'SABO_FILE <path>' lines -- a later
    # header resets the block; any other non-blank line there is
    # files-count. Classes: files-missing (no header, incl. legacy
    # marker-only output), files-count (bad or !=n count, duplicates,
    # malformed path: absolute, '..' segment, backslash, empty,
    # leading/trailing space, embedded CR), files-mismatch (parsed
    # set != diff set vs recorded base, or diff uncomputable).
    # Rejected+invalid block -> unverified files-* (a rejection whose
    # declared scope cannot be verified proves nothing).
    if [ -z "$_marker_class" ]; then
      _fb_header=0; _fb_bad_n=0; _fb_n=0; _fb_bad_between=0; _fb_bad_path=0
      _fb_paths=(); _fb_lines=()
      if [ -r "$_capture_file" ]; then
        while IFS= read -r _fb_line || [ -n "$_fb_line" ]; do
          _fb_lines+=("${_fb_line%$'\r'}")
        done < "$_capture_file"
      fi
      _fb_last=-1; _fb_i=0
      while [ "$_fb_i" -lt "${#_fb_lines[@]}" ]; do
        case "${_fb_lines[$_fb_i]}" in *[![:space:]]*) _fb_last="$_fb_i" ;; esac
        _fb_i=$((_fb_i + 1))
      done
      _fb_i=0
      while [ "$_fb_i" -lt "$_fb_last" ]; do
        _fb_line="${_fb_lines[$_fb_i]}"
        case "$_fb_line" in
          SABO_FILES|'SABO_FILES '*)
            _fb_header=1; _fb_paths=(); _fb_bad_between=0
            if [[ "$_fb_line" =~ ^SABO_FILES\ ([0-9]+)$ ]]; then
              _fb_n="${BASH_REMATCH[1]}"; _fb_bad_n=0
            else
              _fb_n=0; _fb_bad_n=1
            fi
            ;;
          'SABO_FILE '*)
            if [ "$_fb_header" -eq 1 ]; then _fb_paths+=("${_fb_line#SABO_FILE }"); fi
            ;;
          *)
            if [ "$_fb_header" -eq 1 ]; then
              case "$_fb_line" in *[![:space:]]*) _fb_bad_between=1 ;; esac
            fi
            ;;
        esac
        _fb_i=$((_fb_i + 1))
      done
      if [ "$_fb_header" -eq 0 ]; then
        _marker_class="files-missing"
      elif [ "$_fb_bad_n" -eq 1 ] || [ "$_fb_bad_between" -eq 1 ] || [ "${#_fb_paths[@]}" -ne "$_fb_n" ]; then
        _marker_class="files-count"
      else
        declare -A _fb_seen=()
        _fb_j=0
        while [ "$_fb_j" -lt "${#_fb_paths[@]}" ]; do
          _fb_p="${_fb_paths[$_fb_j]}"
          case "$_fb_p" in
            ''|/*|*' '|' '*) _fb_bad_path=1 ;;
          esac
          case "$_fb_p" in
            *'\'*) _fb_bad_path=1 ;;
          esac
          case "/$_fb_p/" in *"/../"*) _fb_bad_path=1 ;; esac
          case "$_fb_p" in *$'\r'*) _fb_bad_path=1 ;; esac
          if [ -n "${_fb_seen[$_fb_p]:-}" ]; then _fb_bad_path=1; fi
          _fb_seen["$_fb_p"]=1
          _fb_j=$((_fb_j + 1))
        done
        if [ "$_fb_bad_path" -eq 1 ]; then _marker_class="files-count"; fi
      fi
      if [ -z "$_marker_class" ]; then
        _fb_branch="${BRANCH:-opencode/$TICKET}"
        _fb_base="$(git -C "$REAL_DIR" config --get "branch.${_fb_branch}.opencodeBase" 2>/dev/null || true)"
        [ -n "$_fb_base" ] || _fb_base="$BASE"
        _fb_ref=""
        if git -C "$REAL_DIR" rev-parse --verify -q "origin/${_fb_base}^{commit}" >/dev/null 2>&1; then
          _fb_ref="origin/$_fb_base"
        elif git -C "$REAL_DIR" rev-parse --verify -q "${_fb_base}^{commit}" >/dev/null 2>&1; then
          _fb_ref="$_fb_base"
        fi
        _fb_mb=""
        [ -n "$_fb_ref" ] && _fb_mb="$(git -C "$REAL_DIR" merge-base "$_fb_ref" "$_outcome_sha" 2>/dev/null || true)"
        _fb_tmp="$STATE/.sabo-files-diff.$$.tmp"
        _fb_ok=1
        if [ -z "$_fb_mb" ] || ! git -C "$REAL_DIR" diff --name-status -z --find-renames "$_fb_mb" "$_outcome_sha" >"$_fb_tmp" 2>/dev/null; then
          _fb_ok=0
        fi
        if [ "$_fb_ok" -eq 0 ]; then
          echo "opencode-exec: FAIL: review verdict files-mismatch for ticket $TICKET in $REAL_DIR: cannot compute diff set (base=$_fb_base); unverified review outcome recorded" >&2
          _marker_class="files-mismatch"
        else
          _fb_computed=()
          while IFS= read -r -d '' _fb_st || [ -n "$_fb_st" ]; do
            case "$_fb_st" in
              R*|C*)
                IFS= read -r -d '' _fb_src || break
                IFS= read -r -d '' _fb_dst || break
                _fb_computed+=("$_fb_dst") ;;
              *)
                IFS= read -r -d '' _fb_p2 || break
                _fb_computed+=("$_fb_p2") ;;
            esac
          done < "$_fb_tmp"
          _fb_want=""; _fb_got=""
          if [ "${#_fb_computed[@]}" -gt 0 ]; then _fb_want="$(printf '%s\n' "${_fb_computed[@]}" | LC_ALL=C sort -u)"; fi
          if [ "${#_fb_paths[@]}" -gt 0 ]; then _fb_got="$(printf '%s\n' "${_fb_paths[@]}" | LC_ALL=C sort)"; fi
          if [ "$_fb_got" != "$_fb_want" ]; then _marker_class="files-mismatch"; fi
        fi
        rm -f "$_fb_tmp" 2>/dev/null || true
      fi
    fi
    if [ -z "$_marker_class" ]; then
      _row_outcome="ok"
      [ "$_verdict" = "rejected" ] && _row_outcome="rejected"
      if ! ledger_append_locked "$_outcome_file" \
          "$(printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class')" \
          "$(date +%s)" "$(date -u +%FT%TZ)" "$TICKET" "$_outcome_sha" "$_row_outcome" "$MODEL" "$LANE" "marker"; then
        echo "opencode-exec: WARN: could not append review outcome to $_outcome_file for ticket $TICKET; review dispatch exit preserved" >&2
      fi
      if [ "$_row_outcome" = "rejected" ]; then
        echo "opencode-exec: WARN: review verdict rejected for ticket $TICKET head=$_outcome_sha; recorded rejected outcome in $_outcome_file (dispatch rc 0)" >&2
      fi
    else
      # ADR-016: failure classes still record durable evidence — an
      # 'unverified' row (latest-wins revokes any earlier ok for this
      # ticket+head in pr-gate) instead of no row. Append failure only
      # warns; rc behavior unchanged.
      if ! ledger_append_locked "$_outcome_file" \
          "$(printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class')" \
          "$(date +%s)" "$(date -u +%FT%TZ)" "$TICKET" "$_outcome_sha" "unverified" "$MODEL" "$LANE" "$_marker_class"; then
        echo "opencode-exec: WARN: could not append unverified review outcome to $_outcome_file for ticket $TICKET; review dispatch exit preserved" >&2
      fi
      echo "opencode-exec: FAIL: review verdict marker $_marker_class for ticket $TICKET in $REAL_DIR (child rc=$rc; capture at $_capture_file); unverified review outcome recorded" >&2
      if [ "$rc" -eq 0 ]; then rc=1; fi
    fi
    ;;
esac
return 0
}

# record_as_run_review: as-run record + delivery receipt (globals: _outcome_sha)
record_as_run_review() {
# As-run reviewer model evidence (deerflow-port S3): after the marker
# outcome block, record which model actually served this review session
# into $STATE_ROOT/review-model-checks.tsv (latest-wins sidecar; the
# checker maps every evidence gap to an 'unknown' row and pr-merge
# stamps ok as-run models, stamps '(unverified)' on unknown, and
# refuses merge on mismatch). Best-effort: warns only, rc preserved.
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  _review_checker="$ROOT/scripts/check-review-model.sh"
  if [ -x "$_review_checker" ]; then
    _review_rc=0
    bash "$_review_checker" --record "$MODEL_STATE/data/opencode/opencode.db" "${EFFECTIVE_SESSION_ID:-}" \
      "$REVIEW_PRE_MAX" "$REVIEW_WIN_START" "$REVIEW_WIN_END" "$MODEL" "$TICKET" "$REPO_LOG" "${_outcome_sha:-}" \
      "$STATE_ROOT/review-model-checks.tsv" || _review_rc=$?
    if [ "$_review_rc" -ne 0 ]; then
      echo "opencode-exec: WARN: as-run review model record failed (exit $_review_rc) for ticket $TICKET; dispatch outcome unchanged" >&2
    fi
  else
    echo "opencode-exec: WARN: check-review-model.sh missing at $_review_checker; as-run review evidence not recorded for ticket $TICKET" >&2
  fi
  # Delivery receipt (deerflow-port S4): after the as-run record (so
  # the receipt sees the freshest sidecar), build the zero-token
  # receipt for this ticket+head into the run dir. Evidence, not a
  # gate: missing builder or build failure warns only, rc preserved.
  _receipt_bin="$ROOT/scripts/delivery-receipt.sh"
  if [ -x "$_receipt_bin" ] && [ -n "${_outcome_sha:-}" ]; then
    _receipt_rc=0
    bash "$_receipt_bin" --ticket "$TICKET" --repo "$REPO_LOG" --head "$_outcome_sha" \
      --state-dir "$STATE_ROOT" || _receipt_rc=$?
    if [ "$_receipt_rc" -ne 0 ]; then
      echo "opencode-exec: WARN: delivery receipt build failed (exit $_receipt_rc) for ticket $TICKET; dispatch outcome unchanged" >&2
    fi
  elif [ ! -x "$_receipt_bin" ]; then
    echo "opencode-exec: WARN: delivery-receipt.sh missing at $_receipt_bin; receipt not built for ticket $TICKET" >&2
  fi
fi
return 0
}

remote_branch_sha() { # <branch>: authoritative remote tip via ls-remote (empty on ANY failure; never trips caller set -e -- empty = mismatch fail-closed)
  git -C "$REAL_DIR" ls-remote origin "refs/heads/$1" 2>/dev/null | awk 'NR==1{print $1}' || true
}

# run_scripted_commit: scripted stage/scan/commit/push invocation (globals: rc _scripted_exit _credential_blocked)
run_scripted_commit() {
# Scripted stage/scan/commit/push (G7): non-plan rc==0 lanes leave changes
# uncommitted; wrapper stages/scans/commits/pushes via scripted-commit.sh.
# 0/10 proceed; 21 credential-blocked: no stash (ledger BLOCKED-CREDENTIAL,
# tree dirty unstaged, wrapper exit 1); 22/23/24 fall through to dirty-finish
# (23: clean post-commit, restore proceeds). Wrapper exits with helper code
# for 22/23/24 when exec rc==0 (21 keeps exit-1; nonzero exec rc always wins).
_credential_blocked=0
_blocked_ref="BLOCKED-CREDENTIAL"
_scripted_exit=0
if [ "$rc" -eq 0 ] && [ "$AGENT" != "plan" ]; then
  # C2 (v1 step 2): agent self-commits -> reset --soft to pre-spawn HEAD (normal scan path).
  # non-ancestor HEADs fail closed (never --soft across divergence).
  _pre_head="$(cat "$STATE/pre-spawn-head" 2>/dev/null || true)"
  _cur_head="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
  _cur_branch="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
  _c2_fail=0
  if [ -n "$_pre_head" ] && [ -n "$_cur_head" ] && [ "$_cur_head" != "$_pre_head" ] && [ "$_cur_branch" != "$BRANCH" ]; then
    # Stranded commits (MUST 3 fix): committed off-branch/detached -> fail closed naming SHA (clean no-commit switches keep restore path).
    echo "opencode-exec: FAIL: ticket $TICKET work stranded: HEAD $_cur_head on '${_cur_branch:-detached HEAD}' != pre-spawn $_pre_head on $BRANCH; preserve it yourself (git -C $REAL_DIR branch <name> $_cur_head) or rerun; refusing silent restore-to-base success" >&2
    _c2_fail=1
  elif [ -n "$_pre_head" ] && [ "$_cur_branch" = "$BRANCH" ] && [ -n "$_cur_head" ] && [ "$_cur_head" != "$_pre_head" ]; then
    if git -C "$REAL_DIR" merge-base --is-ancestor "$_pre_head" "$_cur_head" 2>/dev/null; then
      if git -C "$REAL_DIR" reset --soft "$_pre_head" >/dev/null 2>&1; then
        echo "opencode-exec: agent-committed work on $BRANCH reset --soft to pre-spawn HEAD $_pre_head for the normal scan/commit/push path (ticket $TICKET)" >&2
      else
        echo "opencode-exec: FAIL: git reset --soft to pre-spawn HEAD $_pre_head failed on $BRANCH for ticket $TICKET; refusing to proceed (agent commits left in place, nothing pushed by this path)" >&2
        _c2_fail=1
      fi
    else
      echo "opencode-exec: FAIL: ticket branch $BRANCH HEAD $_cur_head is not descended from pre-spawn HEAD $_pre_head (rewritten history) for ticket $TICKET; refusing reset --soft (would orphan agent commits); nothing pushed by this path" >&2
      _c2_fail=1
    fi
  fi
  if [ "$_c2_fail" -eq 1 ]; then
    _scripted_exit=24
  else
  _pre_rc=0
  _pre_dirty="$(dirty_lines "$REAL_DIR")" || _pre_rc=$?
  if [ "$_pre_rc" -eq 0 ] && [ -n "$_pre_dirty" ]; then
    _sc_err=""
    _sc_out=""
    _sc_rc=0
    _sc_err="$(mktemp 2>/dev/null || true)"
    if [ -n "$_sc_err" ]; then
      _sc_out="$(scripted_commit_push "$REAL_DIR" "$BRANCH" "$TICKET" "$(scripted_commit_message_of "$LANE" "$TICKET")" 2>"$_sc_err")" || _sc_rc=$?
      cat "$_sc_err" >&2 2>/dev/null || true
      if grep -qF "BLOCKED-JUNK-PATH" "$_sc_err" 2>/dev/null; then
        _blocked_ref="BLOCKED-JUNK-PATH"
      fi
      rm -f "$_sc_err"
    else
      scripted_commit_push "$REAL_DIR" "$BRANCH" "$TICKET" "$(scripted_commit_message_of "$LANE" "$TICKET")" >/dev/null || _sc_rc=$?
    fi
    case "$_sc_rc" in
      0)
        # C2 invariant: remote SHA == local SHA required (never silent 0).
        _vr="$(remote_branch_sha "$BRANCH")"; _lh="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
        if [ -n "$_vr" ] && [ "$_vr" = "$_lh" ]; then
          echo "opencode-exec: scripted commit pushed ${_sc_out:-unknown} on $BRANCH for ticket $TICKET (remote == local $_lh)" >&2
        else
          _scripted_exit=23
          echo "opencode-exec: FAIL: post-push remote SHA '${_vr:-unknown}' != local HEAD '${_lh:-unknown}' on $BRANCH for ticket $TICKET (push guarantee violated); wrapper exit 23 (exec rc 0)" >&2
        fi ;;
      10) ;;
      21)
        _credential_blocked=1
        _scripted_exit=1
        echo "opencode-exec: FAIL: credential scan blocked scripted commit for ticket $TICKET on $BRANCH; staged-scan block leaves tree dirty unstaged, range-scan block leaves its local commit unpushed (no stash either way); wrapper exit 1 (exec rc 0)" >&2 ;;
      22)
        _scripted_exit=22
        echo "opencode-exec: FAIL: scripted commit wrong-branch (exit 22) for ticket $TICKET; falling through to dirty-finish handling for leftovers; wrapper exit 22 (exec rc 0)" >&2 ;;
      23)
        _scripted_exit=23
        echo "opencode-exec: FAIL: scripted push failed (exit 23) for ticket $TICKET; local commit ${_sc_out:-unknown} on $BRANCH exists, tree clean post-commit, restore proceeds; wrapper exit 23 (exec rc 0)" >&2 ;;
      24)
        _scripted_exit=24
        echo "opencode-exec: FAIL: scripted commit failed (exit 24) for ticket $TICKET; falling through to dirty-finish handling for leftovers; wrapper exit 24 (exec rc 0)" >&2 ;;
      *)
        echo "opencode-exec: WARN: scripted commit failed (exit $_sc_rc) for ticket $TICKET; falling through to dirty-finish handling for leftovers" >&2 ;;
    esac
  elif [ "$_cur_branch" = "$BRANCH" ]; then
      # C2 clean-but-ahead: range-scan + push unpushed ticket-branch commits.
    _lh_now="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"; _remote_tip="$(remote_branch_sha "$BRANCH")"
    if [ -n "$_lh_now" ] && [ "$_lh_now" != "$_remote_tip" ]; then
      _sc_rc=0; _sc_out=""
      _sc_out="$(scripted_push_range "$REAL_DIR" "$BRANCH" "$TICKET")" || _sc_rc=$?
      case "$_sc_rc" in
        0)
          _vr="$(remote_branch_sha "$BRANCH")"
          if [ -n "$_vr" ] && [ "$_vr" = "$_lh_now" ]; then
            echo "opencode-exec: clean-ahead commits pushed ${_sc_out:-unknown} on $BRANCH for ticket $TICKET (remote == local $_lh_now)" >&2
          else
            _scripted_exit=23
            echo "opencode-exec: FAIL: post-push remote SHA '${_vr:-unknown}' != local HEAD '$_lh_now' on $BRANCH for ticket $TICKET (push guarantee violated); wrapper exit 23 (exec rc 0)" >&2
          fi ;;
        10) ;;
        21)
          _credential_blocked=1
          _scripted_exit=1
          echo "opencode-exec: FAIL: credential range scan blocked push of ahead commits for ticket $TICKET on $BRANCH; local commits stay unpushed (no stash); wrapper exit 1 (exec rc 0)" >&2 ;;
        22)
          _scripted_exit=22
          echo "opencode-exec: FAIL: clean-ahead push wrong-branch (exit 22) for ticket $TICKET; wrapper exit 22 (exec rc 0)" >&2 ;;
        23)
          _scripted_exit=23
          echo "opencode-exec: FAIL: clean-ahead push failed (exit 23) for ticket $TICKET; local commit ${_sc_out:-unknown} on $BRANCH exists, tree clean, restore proceeds; wrapper exit 23 (exec rc 0)" >&2 ;;
        24)
          _scripted_exit=24
          echo "opencode-exec: FAIL: clean-ahead push failed (exit 24) for ticket $TICKET; wrapper exit 24 (exec rc 0)" >&2 ;;
        *)
          echo "opencode-exec: WARN: clean-ahead push failed (exit $_sc_rc) for ticket $TICKET" >&2 ;;
      esac
    fi
  fi
  fi
fi
return 0
}

write_dispatch_outcome() { # <final-rc>: append the one outcomes row (locked)
  local _orc="${1:-$rc}"
  if ! ledger_append_locked "$_dispatch_outcomes_file" \
      "$(printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha')" \
      "$(date +%s)" "$(date -u +%FT%TZ)" "$TICKET" "$LANE" "$REPO_LOG" "$_orc" "$_dispatch_head"; then
    echo "opencode-exec: WARN: could not append run outcome to $_dispatch_outcomes_file for ticket $TICKET; dispatch exit preserved" >&2
  fi
  return 0
}

# restore_and_finish: restore pre-dispatch branch (globals: RESTORE_BRANCH _restored_current _restored_dirty _dirty_status_rc)
restore_and_finish() {
# Restore the pre-dispatch branch (falling back to BASE) whenever the tree
# is clean and the checkout is not already there — even if the agent
# switched branches cleanly — so runs never strand the main checkout.
_restored_current="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
_dirty_status_rc=0
_restored_dirty="$(dirty_lines "$REAL_DIR")" || _dirty_status_rc=$?
RESTORE_BRANCH="${START_BRANCH:-$BASE}"
case "$RESTORE_BRANCH" in
  ""|opencode/*) RESTORE_BRANCH="$BASE" ;;
esac
# E1: a failed post-run git status is dirty/unknown, never clean.
if [ "$_dirty_status_rc" -ne 0 ]; then
  echo "opencode-exec: WARN: git status failed (exit $_dirty_status_rc) in $REAL_DIR after run; treating tree as dirty/unknown" >&2
  _restored_dirty="git-status-failed"
fi
# E4 dirty finish: stash the leftovers under the ticket ID, ledger the
# strand, and file an ACTION ticket, so a half-finished run never blocks
# the repo silently until a human notices a warning. Executor exit code
# is preserved exactly in every branch below (ledger/ticket/stash
# failures warn only). The platform-root ATTENTION/RISK-LOG exemption
# already ran inside dirty_lines, so exempt-only dirt never stashes.
return 0
}

dirty_finish_ticket_file() { # <stash_ref> <summary> <action>
  local _f
  _f="$STATE_ROOT/tickets/$(queue_slug "${REPO_LOG:-platform}")__$TICKET-dirty-finish.md"
  mkdir -p "$STATE_ROOT/tickets" || return 1
  {
    printf '# ACTION dirty-finish ticket=%s\n\n' "$TICKET"
    printf 'Kind: ACTION\nTicket: %s\nDir: %s\nBranch: %s\nRestore branch: %s\nStash: %s\n\n' \
      "$TICKET" "$REAL_DIR" "${_restored_current:--}" "$RESTORE_BRANCH" "$1"
    printf '%s\n\n%s\n' "$2" "$3"
  } >"$_f"
}

dirty_finish_ticket() { # <stash_ref>
  local _ref="$1" _bin="${OPENCODE_EXEC_TICKET_BIN:-$ROOT/scripts/ticket.sh}"
  local _tok _summary _action _t_rc=0 _t_out=""
  _tok="$(printf '%s' "${REPO_LOG:-platform}" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_')"
  [ -n "$_tok" ] || _tok="platform"
  _summary="dirty-finish ticket=$TICKET stash=$_ref"
  if [ "$_ref" = "BLOCKED-CREDENTIAL" ]; then
    # Credential-blocked (G7): name blocked file PATHS only, never values.
    _blocked_paths="$(printf '%s\n' "${_restored_dirty:-}" | sed 's/^...//' | paste -sd' ' - 2>/dev/null || true)"
    _action="Credential scan blocked the scripted commit for ticket $TICKET in $REAL_DIR; no commit, no stash (credential material must not enter stash history). Blocked file paths: ${_blocked_paths:-unknown}. Tree left dirty unstaged on branch ${_restored_current:--}. Inspect those files, remove the credential material yourself, then rerun or commit manually; restore branch $RESTORE_BRANCH only once the tree is clean."
  elif [ "$_ref" = "BLOCKED-JUNK-PATH" ]; then
    _blocked_paths="$(printf '%s\n' "${_restored_dirty:-}" | sed 's/^...//' | paste -sd' ' - 2>/dev/null || true)"
    _action="Junk-path refusal blocked the scripted commit for ticket $TICKET in $REAL_DIR; no commit, no stash (junk paths stay out of history; manual owner commit is the override). Blocked file paths: ${_blocked_paths:-unknown}. Tree left dirty unstaged on branch ${_restored_current:--}. Remove or ignore those paths yourself, then rerun or commit manually; restore branch $RESTORE_BRANCH only once the tree is clean."
  elif [[ "$_ref" == PATCH:* ]]; then
    _action="Junk-path refusal blocked the scripted commit for ticket $TICKET in $REAL_DIR; work saved as a 0600 patch (never committed/pushed): ${_ref#PATCH:}. Checkout reset clean and restored toward $RESTORE_BRANCH; ticket failed (wrapper exit 1). Apply manually if wanted: git -C $REAL_DIR apply ${_ref#PATCH:}; inspect paths, remove junk, commit manually."
  elif [ "$_ref" = "FAILED" ]; then
    _action="Dirty finish for ticket $TICKET in $REAL_DIR; stash FAILED. Inspect manually (git -C $REAL_DIR status), commit or stash the changes, then restore branch $RESTORE_BRANCH."
  else
    _action="Dirty finish for ticket $TICKET in $REAL_DIR stashed as $_ref. Restore with: git -C $REAL_DIR stash apply $_ref; inspect, commit or drop, then restore branch $RESTORE_BRANCH."
  fi
  if [ -x "$_bin" ]; then
    _t_out="$(bash "$_bin" new --category ACTION --repo "$_tok" --branch "${_restored_current:--}" --summary "$_summary" --action "$_action" 2>&1)" || _t_rc=$?
    if [ "$_t_rc" -ne 0 ]; then
      echo "opencode-exec: WARN: dirty-finish ACTION ticket creation failed (exit $_t_rc) for ticket $TICKET: $_t_out; executor exit preserved" >&2
      dirty_finish_ticket_file "$_ref" "$_summary" "$_action" \
        || echo "opencode-exec: WARN: dirty-finish ticket file fallback also failed for ticket $TICKET; executor exit preserved" >&2
    fi
  else
    dirty_finish_ticket_file "$_ref" "$_summary" "$_action" \
      || echo "opencode-exec: WARN: dirty-finish ticket file failed for ticket $TICKET; executor exit preserved" >&2
  fi
}

# finalize_run: dirty-finish + final outcome/exit (globals: rc _scripted_exit _final_rc)
finalize_run() {
if [ -n "$_restored_dirty" ]; then
  _df_ts="$(date +%s)"
  _df_iso="$(date -u -d "@$_df_ts" +%FT%TZ 2>/dev/null || date -u +%FT%TZ)"
  if [ "$_dirty_status_rc" -eq 0 ]; then
    _df_files="$(printf '%s\n' "$_restored_dirty" | grep -c . || true)"
  else
    _df_files=-1
  fi
  _stash_rc=0
  # E1 recovery (v1 step 2): junk blocks save a 0600 patch + reset clean (ticket failed); credential blocks NEVER patch.
  _patch_ok=0; _patch_file="$STATE/blocked-commit.patch"; _patch_tmp="$STATE/.blocked-commit.patch.tmp"
  if [ "$_credential_blocked" = "1" ] && [ "${_blocked_ref:-}" = "BLOCKED-JUNK-PATH" ]; then
    # Scan temp BEFORE any patch artifact exists (SHOULD 3): junk gate
    # fires before content scanners; any hit/unavailable -> credential block.
    if [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
      git -C "$REAL_DIR" add -N -A -- ':!ATTENTION.md' ':!RISK-LOG.md' >/dev/null 2>&1 || true
      git -C "$REAL_DIR" diff HEAD -- . ':!ATTENTION.md' ':!RISK-LOG.md' >"$_patch_tmp" 2>/dev/null || true
    else
      git -C "$REAL_DIR" add -N -A >/dev/null 2>&1 || true
      git -C "$REAL_DIR" diff HEAD >"$_patch_tmp" 2>/dev/null || true
    fi
    _patch_clean=1
    if [ -f "$ROOT/scripts/check-brief-secrets.sh" ]; then
      bash "$ROOT/scripts/check-brief-secrets.sh" <"$_patch_tmp" >/dev/null 2>&1 || _patch_clean=0
    else
      _patch_clean=0
    fi
    _gl="$(command -v gitleaks 2>/dev/null || true)"
    if [ "$_patch_clean" -eq 1 ]; then
      if [ -n "$_gl" ]; then
        # Version-defensive --no-git (mirrors scripted-commit.sh): without
        # it, gitleaks treats a plain patch FILE as a directory source,
        # errors "Not a directory", scans 0 bytes, exits 0 (no-op scan).
        _gl_help="$("$_gl" detect --help 2>&1 || true)"; _gl_flags=""
        case "$_gl_help" in *"--no-git"*) _gl_flags="$_gl_flags --no-git" ;; esac
        case "$_gl_help" in *"--redact"*) _gl_flags="$_gl_flags --redact" ;; esac
        # shellcheck disable=SC2086 # intentional word-split: fixed flag list
        "$_gl" detect --source "$_patch_tmp" $_gl_flags >/dev/null 2>&1 || _patch_clean=0
      else
        _patch_clean=0
      fi
    fi
    if [ "$_patch_clean" -eq 1 ] && [ -s "$_patch_tmp" ]; then
      mv "$_patch_tmp" "$_patch_file"; chmod 600 "$_patch_file" 2>/dev/null || true
      if [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
        # Bare reset --hard (pathspec hard reset is invalid): save exempt contents first, restore after.
        for _ef in ATTENTION.md RISK-LOG.md; do
          if [ -f "$REAL_DIR/$_ef" ]; then cp -p "$REAL_DIR/$_ef" "$STATE/exempt-save-$_ef" 2>/dev/null || true; fi
        done
        git -C "$REAL_DIR" reset --hard -q HEAD >/dev/null 2>&1 || true
        git -C "$REAL_DIR" clean -fd -e ATTENTION.md -e RISK-LOG.md >/dev/null 2>&1 || true
        for _ef in ATTENTION.md RISK-LOG.md; do
          if [ -f "$STATE/exempt-save-$_ef" ]; then cp -p "$STATE/exempt-save-$_ef" "$REAL_DIR/$_ef" 2>/dev/null || true; rm -f "$STATE/exempt-save-$_ef"; fi
        done
      else
        git -C "$REAL_DIR" reset --hard -q HEAD >/dev/null 2>&1 || true
        git -C "$REAL_DIR" clean -fd >/dev/null 2>&1 || true
      fi
      [ -z "$(dirty_lines "$REAL_DIR" 2>/dev/null || true)" ] && _patch_ok=1
    else
      rm -f "$_patch_tmp" 2>/dev/null || true
      git -C "$REAL_DIR" reset -q >/dev/null 2>&1 || true # clear intent-to-add; quarantine untouched
    fi
    if [ "$_patch_ok" -ne 1 ]; then rm -f "$_patch_file" 2>/dev/null || true; fi
  fi
  # Platform root (same condition as dirty_lines exemption): exempt
  # ATTENTION.md/RISK-LOG.md stay in the tree untouched, never swept
  # into the dirty-finish stash; all other dirt (tracked + untracked)
  # is stashed as before. Non-root behavior unchanged.
  if [ "$_patch_ok" -eq 1 ]; then
    _stash_ref="PATCH:$_patch_file"
    _restored_dirty=""
  elif [ "$_credential_blocked" = "1" ]; then
    # G7 credential-blocked: do NOT stash. Sentinel rc keeps the tree
    # dirty below (no branch restore), ledger ref is BLOCKED-CREDENTIAL.
    _stash_rc=21
    _stash_ref="${_blocked_ref:-BLOCKED-CREDENTIAL}"
  elif [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
    git -C "$REAL_DIR" stash push --include-untracked -m "sabo dirty-finish ticket=$TICKET ts=$_df_ts" -- ':!ATTENTION.md' ':!RISK-LOG.md' >/dev/null 2>&1 || _stash_rc=$?
  else
    git -C "$REAL_DIR" stash push --include-untracked -m "sabo dirty-finish ticket=$TICKET ts=$_df_ts" >/dev/null 2>&1 || _stash_rc=$?
  fi
  if [ "$_patch_ok" -eq 1 ]; then
    :
  elif [ "$_credential_blocked" = "1" ]; then
    :
  elif [ "$_stash_rc" -eq 0 ]; then
    _stash_ref="$(git -C "$REAL_DIR" rev-parse 'stash@{0}' 2>/dev/null || true)"
    [ -n "$_stash_ref" ] || _stash_ref="unknown"
  else
    _stash_ref="FAILED"
  fi
  _df_ledger="$STATE_ROOT/dirty-finishes.tsv"
  if ! ledger_append_locked "$_df_ledger" \
      "$(printf 'ts_epoch\tts_iso\tticket\tdir\tbranch\tstash_ref\tdirty_files\texec_rc')" \
      "$_df_ts" "$_df_iso" "$TICKET" "$REAL_DIR" "${_restored_current:--}" "$_stash_ref" "$_df_files" "$rc"; then
    echo "opencode-exec: WARN: could not append dirty-finish ledger row to $_df_ledger for ticket $TICKET; executor exit preserved" >&2
  fi
  dirty_finish_ticket "$_stash_ref"
  if [ "$_patch_ok" -eq 1 ]; then
    echo "opencode-exec: FAIL: junk-path blocked commit for ticket $TICKET in $REAL_DIR; work saved to patch $_patch_file (0600, not committed/pushed), checkout reset clean, ticket failed; wrapper exit 1 (exec rc 0)" >&2
  elif [ "$_credential_blocked" = "1" ] && [ "${_blocked_ref:-}" = "BLOCKED-JUNK-PATH" ]; then
    echo "opencode-exec: FAIL: junk-path blocked dirty finish for ticket $TICKET in $REAL_DIR: NO stash made (stash_ref=BLOCKED-JUNK-PATH); checkout left dirty unstaged on ${_restored_current:-detached HEAD} — remove/ignore the junk paths yourself, then commit manually and restore $RESTORE_BRANCH" >&2
  elif [ "$_credential_blocked" = "1" ]; then
    echo "opencode-exec: FAIL: credential-blocked dirty finish for ticket $TICKET in $REAL_DIR: NO stash made (stash_ref=$_stash_ref); checkout left dirty unstaged on ${_restored_current:-detached HEAD} — remove credential material from the blocked files, then commit manually and restore $RESTORE_BRANCH" >&2
  elif [ "$_stash_rc" -eq 0 ]; then
    echo "opencode-exec: WARN: dirty finish for ticket $TICKET in $REAL_DIR stashed as $_stash_ref; restoring branch $RESTORE_BRANCH" >&2
    _restored_dirty=""
  else
    echo "opencode-exec: WARN: checkout left on ${_restored_current:-detached HEAD} in $REAL_DIR (uncommitted changes after run); dirty-finish stash failed — commit, stash, or check out manually before the next dispatch" >&2
  fi
fi
if [ -z "$_restored_dirty" ] && [ "$_restored_current" != "$RESTORE_BRANCH" ]; then
  _restore_rc=0
  git -C "$REAL_DIR" checkout --quiet "$RESTORE_BRANCH" 2>/dev/null || _restore_rc=$?
  if [ "$_restore_rc" -ne 0 ]; then
    echo "opencode-exec: FAIL: could not restore branch $RESTORE_BRANCH in $REAL_DIR (checkout exit $_restore_rc); checkout left on ${_restored_current:-detached HEAD}" >&2
    # Preserve a nonzero executor rc (restore failure must not mask it);
    # rc==0 still surfaces the restore failure, or the G7 scripted
    # outcome (22/23/24 via _scripted_exit; credential-blocked never
    # reaches restore because the tree stays dirty). The outcomes row
    # carries this same final rc.
    if [ "$rc" -ne 0 ]; then
      _final_rc="$rc"
    elif [ "$_scripted_exit" -ne 0 ]; then
      _final_rc="$_scripted_exit"
    else
      _final_rc=1
    fi
    write_dispatch_outcome "$_final_rc"
    exit "$_final_rc"
  fi
fi
if [ "$rc" -eq 0 ] && [ "$_scripted_exit" -ne 0 ]; then
  _final_rc="$_scripted_exit"
else
  _final_rc="$rc"
fi
write_dispatch_outcome "$_final_rc"
exit "$_final_rc"
return 0
}
