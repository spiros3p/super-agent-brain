#!/usr/bin/env bash
# remote-payload.sh - sourced library: prompt secret/risk gates, pure
# request-body builders and the body-only session-setup senders, reply-text
# parsing (session id, last assistant text, workspace path, running
# state), effective-timeout config, model/variant/lane resolution, lane
# task header, and dispatch-log / last-run / transcript state helpers.
# Split from remote-api.sh by the payload/config seam (audit-p0 B6) so each
# lib stays <=600 lines; same shell process as the entry (globals/FDs shared).
# Sourced by remote-opencode-exec.sh after SCRIPT_DIR/ROOT are set.
# shellcheck disable=SC2154 # SCRIPT_DIR/ROOT set by the entry before sourcing


CHECK_SECRETS="$SCRIPT_DIR/check-brief-secrets.sh"
# Scan prompt text before any session create. Fail closed 64. Never echoes text.
check_prompt_for_secrets() {
  local text="${1:-}"
  if [ ! -f "$CHECK_SECRETS" ]; then
    echo "remote-opencode-exec: missing secret checker: $CHECK_SECRETS" >&2
    return 64
  fi
  if ! printf '%s' "$text" | ( close_lock_fds_in_child; bash "$CHECK_SECRETS" ) >/dev/null 2>&1; then
    echo "remote-opencode-exec: prompt blocked by secret scan (strip secrets before dispatch)" >&2
    return 64
  fi
  return 0
}


CHECK_RISK="$SCRIPT_DIR/check-brief-risk.sh"
REMOTE_OWNER_CONFIRMATION=""
REMOTE_CONFIRM_REPO=""
REMOTE_CONFIRM_TICKET=""
REMOTE_CONFIRM_BRIEF_SHA256=""
# Risk scan beside the secret scan at every prompt site (audit-p0 G5):
# run check-brief-risk.sh on the same prompt text. Scanner missing or
# error -> abort 64 fail-closed. HIGH requires a verified
# --owner-confirmation GitHub reference for --repo (scripts/
# owner-confirm.sh); a supplied confirmation is verified at any level.
# MED proceeds with a WARN note; LOW proceeds. S4 binding: verification
# passes REMOTE_CONFIRM_TICKET + REMOTE_CONFIRM_BRIEF_SHA256 (set by
# cmd_run from the raw --prompt/-- brief text before the lane header is
# prepended -- see scripts/owner-confirm.sh header for the canonical
# hash); internal fixed prompts re-verify against that same binding,
# never against their own text.
check_prompt_risk() {
  local text="${1:-}"
  if [ ! -f "$CHECK_RISK" ]; then
    echo "remote-opencode-exec: missing risk checker: $CHECK_RISK" >&2
    return 64
  fi
  local out="" rc=0 level=""
  out="$(close_lock_fds_in_child; printf '%s' "$text" | bash "$CHECK_RISK" 2>/dev/null)" || rc=$?
  level="$(close_lock_fds_in_child; printf '%s\n' "$out" | sed -n 's/^risk:[[:space:]]*\([A-Z][A-Z]*\).*/\1/p' | head -n 1)"
  case "$rc:$level" in
    0:LOW|0:MED|3:HIGH) ;;
    *) echo "remote-opencode-exec: prompt risk scan failed (check-brief-risk.sh exit $rc, level '${level:-none}'); refusing fail-closed" >&2; return 64 ;;
  esac
  if [ -n "$REMOTE_OWNER_CONFIRMATION" ]; then
    if [ -z "$REMOTE_CONFIRM_REPO" ]; then
      echo "remote-opencode-exec: cannot determine repo for verification; refusing --owner-confirmation unverified" >&2
      return 64
    fi
    if ! ( close_lock_fds_in_child; owner_confirm_verified "$REMOTE_OWNER_CONFIRMATION" "$REMOTE_CONFIRM_REPO" "$REMOTE_CONFIRM_TICKET" "$REMOTE_CONFIRM_BRIEF_SHA256" ); then
      echo "remote-opencode-exec: refusing unverified --owner-confirmation: want a GitHub reference (https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>, .../pull/<n>#issuecomment-<id>, or <owner>/<repo>#<n> for $REMOTE_CONFIRM_REPO) authored by the configured OWNER_CONFIRM_USER containing SABO-APPROVE ticket=$REMOTE_CONFIRM_TICKET brief-sha256=$REMOTE_CONFIRM_BRIEF_SHA256" >&2
      return 64
    fi
  fi
  case "$level" in
    LOW) ;;
    MED) echo "remote-opencode-exec: WARN: prompt risk=MED ($out); proceeding" >&2 ;;
    HIGH)
      if [ -z "$REMOTE_OWNER_CONFIRMATION" ]; then
        echo "remote-opencode-exec: refusing HIGH-risk prompt ($out): pass --owner-confirmation '<owner/repo>#<issue>' or 'https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>' referencing a comment by the configured OWNER_CONFIRM_USER containing SABO-APPROVE ticket=$REMOTE_CONFIRM_TICKET brief-sha256=${REMOTE_CONFIRM_BRIEF_SHA256:-<sha256-of-canonical-brief>} (free text refused)" >&2
        return 64
      fi
      echo "remote-opencode-exec: NOTE: prompt risk=HIGH proceeding with verified owner confirmation ($out)" >&2 ;;
  esac
  return 0
}


# Hard max session age (audit-p0 G6 / P0-4, E2): effective wait deadline is
# min(caller timeout, OPENCODE_RUNNER_MAX_SESSION_SEC, default 3600), even
# when the caller timeout is larger. Invalid/non-positive cap falls back
# to 3600 loudly; invalid timeout falls back to 600 loudly. Leading-zero
# values are canonicalized to decimal ("08" -> 8, "010" -> 10) before any
# comparison/output, so downstream $(( )) arithmetic never hits the octal
# trap; a zero cap ("0"/"000") still falls back to 3600 loudly.
effective_timeout_for() {
  local want="${1:-}" cap="${OPENCODE_RUNNER_MAX_SESSION_SEC:-3600}"
  case "$cap" in
    ''|*[!0-9]*)
      echo "remote-opencode-exec: WARN: invalid OPENCODE_RUNNER_MAX_SESSION_SEC '$cap'; using 3600" >&2
      cap=3600 ;;
    *)
      cap="$(normalize_decimal "$cap")" ;;
  esac
  if [ "$cap" -eq 0 ]; then
    echo "remote-opencode-exec: WARN: invalid OPENCODE_RUNNER_MAX_SESSION_SEC '0'; using 3600" >&2
    cap=3600
  fi
  case "$want" in
    ''|*[!0-9]*)
      echo "remote-opencode-exec: WARN: invalid wait timeout '${want:-}'; using 600" >&2
      want=600 ;;
    *)
      want="$(normalize_decimal "$want")" ;;
  esac
  if [ "$want" -gt "$cap" ]; then printf '%s' "$cap"; else printf '%s' "$want"; fi
}


# True (return 0) when GET /api/session/{id} reports the session still
# running (status/state running-like, or a boolean running=true). Any
# unreadable/unparseable response is treated as not-proven-running.
session_is_running() {
  local sid="${1:-}" raw="" state=""
  [ -n "$sid" ] || return 1
  raw="$(close_lock_fds_in_child; api_get "/api/session/$sid" 2>/dev/null)" || return 1
  state="$(close_lock_fds_in_child; printf '%s' "$raw" | jq -r '((.data.status // .data.state // .status // .state // "") | tostring | ascii_downcase)' 2>/dev/null || true)"
  case "$state" in
    running|run|busy|active|working|in_progress|in-progress) return 0 ;;
    *running*|*busy*)
      case "$state" in
        *not*|*idle*|*complete*|*done*|*finished*) ;;
        *) return 0 ;;
      esac ;;
  esac
  if [ "$(close_lock_fds_in_child; printf '%s' "$raw" | jq -r '(.data.running // .running // false) | tostring' 2>/dev/null || true)" = "true" ]; then
    return 0
  fi
  return 1
}


# Extract session id from create-session response (data.id first, then .id).
session_id_of() {
  ( close_lock_fds_in_child; jq -r '.data.id // .id // empty' ) 2>/dev/null || true
}


# Newest COMPLETE assistant message text. API returns order=desc, newest first,
# so the FIRST complete assistant with non-empty text wins. Complete requires
# finish/stop: finish/finishReason/finish_reason must be stop/completed/complete/
# done/success/finished, or status/state must be completed/complete/done/success/
# finished/stop. finish tool-calls is intermediate (never complete), even with
# time.completed set. time.completed alone never counts. Messages with no
# completion markers are accepted (backward compat). Tool-only messages (no
# text) are skipped via the non-empty text filter. Handles content-string,
# content-array, parts-array, info/parts, text/body shapes, and
# array/messages/data envelopes.
last_assistant_text() {
  ( close_lock_fds_in_child; jq -r '
    def part_text:
      if type == "string" then .
      elif type == "object" then ((.text // .content // .body // empty) | if type == "string" then . else empty end)
      else empty end;
    def msg_text:
      if (.content? | type) == "string" then .content
      elif (.content? | type) == "array" then ([.content[] | part_text] | join("\n"))
      elif (.parts? | type) == "array" then ([.parts[] | part_text] | join("\n"))
      elif (.text? | type) == "string" then .text
      elif (.body? | type) == "string" then .body
      else empty end;
    def msgs:
      if type == "array" then .
      elif type == "object" and (.messages? | type) == "array" then .messages
      elif type == "object" and (.data? | type) == "array" then .data
      else [] end;
    def role_of:
      if type == "object"
      then ((.role // .type // .info.role? // .sender // .author // "") | tostring)
      else "" end;
    def is_assistant: (role_of | ascii_downcase | contains("assist"));
    def is_complete:
      if (has("finish") or has("finishReason") or has("finish_reason")) then
        (((.finish // .finishReason // .finish_reason // "") | tostring) | ascii_downcase)
        | (. == "stop" or . == "completed" or . == "complete" or . == "done" or . == "success" or . == "finished")
      elif (has("status") or has("state")) then
        (((.status // .state // "") | tostring) | ascii_downcase)
        | (. == "completed" or . == "complete" or . == "done" or . == "success" or . == "finished" or . == "stop")
      elif ((.time? | type) == "object") and (.time | has("completed")) then
        false
      else true end;
    (msgs | map(select(is_assistant and is_complete) | msg_text | select(. != "" and . != null)))
    | first // empty
  ' ) 2>/dev/null || true
}


workspace_path_of_text() {
  ( close_lock_fds_in_child; grep -oE '/workspace/[^[:space:]`"'"'"'()]+' | tail -n 1 | sed 's/[.,;:]*$//' ) || true
}


# Pure body builders (tested offline; keep exact contract shapes here).
session_body_of() {
  local dir="$1"
  ( close_lock_fds_in_child; jq -n --arg d "$dir" '{location: {directory: $d}}' )
}


prompt_body_of() {
  local text="$1"
  ( close_lock_fds_in_child; jq -n --arg p "$text" '{text: $p}' )
}


# Pure model body builder. Splits on the FIRST slash: providerID is before,
# id is after (id may itself contain slashes). Rejects values without a slash.
# Optional second arg is the variant: included only when non-empty and not "-".
# Empty variant leaves the key ABSENT (never null/empty string).
model_body_of() {
  local m="$1" v="${2:-}"
  case "$m" in
    */*) ;;
    *) echo "remote-opencode-exec: --model needs providerID/id (got '$m')" >&2; return 64 ;;
  esac
  local prov="${m%%/*}" mid="${m#*/}"
  if [ -n "$v" ] && [ "$v" != "-" ]; then
    ( close_lock_fds_in_child; jq -n --arg p "$prov" --arg i "$mid" --arg v "$v" '{model: {providerID: $p, id: $i, variant: $v}}' )
  else
    ( close_lock_fds_in_child; jq -n --arg p "$prov" --arg i "$mid" '{model: {providerID: $p, id: $i}}' )
  fi
}


# Variant precedence: explicit flag > OPENCODE_RUNNER_VARIANT > lane default.
# Empty result means omit. Normalizes "-" to empty.
resolve_variant() {
  local flag_v="${1:-}" lane_v="${2:-}"
  local v=""
  if [ -n "$flag_v" ]; then v="$flag_v";
  elif [ -n "${OPENCODE_RUNNER_VARIANT:-}" ]; then v="$OPENCODE_RUNNER_VARIANT";
  else v="$lane_v"; fi
  [ "$v" = "-" ] && v=""
  printf '%s' "$v"
}


# Model allowlist mirrors opencode-exec.sh via dispatch-rules.sh (remote
# message style). Returns 64 on violation.
check_model_allowed() {
  local m="$1"
  local custom_providers
  custom_providers="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
  dr_model_shape_ok "remote-opencode-exec:" remote "" "$m" || return 64
  dr_model_provider_ok "remote-opencode-exec:" remote "$m" "$custom_providers" || return 64
}


# Lane file helpers (run derives agent + default variant from the lane file).
lane_file_of() {
  printf '%s/opencode/models/%s.json' "$ROOT" "$1"
}


lane_agent_of() {
  ( close_lock_fds_in_child; jq -r '.agent // empty' "$(lane_file_of "$1")" ) 2>/dev/null || true
}


lane_variant_of() {
  ( close_lock_fds_in_child; jq -r '.variant // empty' "$(lane_file_of "$1")" ) 2>/dev/null || true
}


# Pure agent body builder. Only build|plan.
agent_body_of() {
  local a="$1"
  case "$a" in
    build|plan) ;;
    *) echo "remote-opencode-exec: agent must be build or plan (got '$a')" >&2; return 64 ;;
  esac
  ( close_lock_fds_in_child; jq -n --arg a "$a" '{agent: $a}' )
}


# POST the agent after the model POST, before the prompt.
set_session_agent() {
  local sid="$1" a="$2"
  case "$a" in
    build|plan) ;;
    *) echo "remote-opencode-exec: agent must be build or plan (got '$a')" >&2; exit 64 ;;
  esac
  local body
  body="$(close_lock_fds_in_child; agent_body_of "$a")" || exit 64
  api_post "/api/session/$sid/agent" "$body" 30 >/dev/null
}


# Lane context pack: fixed header prepended to every run task.
# build may edit/run (no commit: leave changes uncommitted for the review
# handoff; no push/merge/tag); plan is read-only, no shell.
remote_task_prompt_of() {
  local lane="$1" agent="$2" model="$3" variant="$4" ticket="$5" task_class="$6"
  shift 6
  local text="$*"
  local vdisplay="${variant:-}"
  [ -z "$vdisplay" ] && vdisplay="-"
  local rules=""
  case "$agent" in
    build) rules="You may edit files and run shell commands on the branch. Do not commit, push, merge, or tag; leave changes uncommitted for the review handoff (the wrapper stages, scans, commits, and pushes post-session; never stage, commit, or push yourself). Stop at reviewable result." ;;
    plan) rules="Read-only: do not edit files, do not run shell commands, do not commit. Answer only." ;;
    *) echo "remote-opencode-exec: agent must be build or plan (got '$agent')" >&2; return 64 ;;
  esac
  printf '[remote-runner lane=%s agent=%s model=%s variant=%s ticket=%s task-class=%s]\n%s\n\n%s\n' \
    "$lane" "$agent" "$model" "$vdisplay" "$ticket" "$task_class" "$rules" "$text"
}


# State dir (existing OPENCODE_EXEC_STATE convention, same resolution as
# dispatch_log_file/write_last_run).
state_dir_of() {
  printf '%s' "${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
}


# Save the full reply text to <state>/<hint>-transcript.txt
# deterministically; prints the path. Hint is sanitized like repo slugs.
save_transcript() {
  local msg="${1:-}" hint="${2:-session}" safe="" st="" path=""
  safe="$(close_lock_fds_in_child; printf '%s' "$hint" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_')"
  [ -n "$safe" ] || safe="session"
  st="$(close_lock_fds_in_child; state_dir_of)"
  without_lock_fds mkdir -p "$st" || return 1
  path="$st/$safe-transcript.txt"
  printf '%s' "$msg" >"$path" || return 1
  printf '%s' "$path"
}


# Repo slug for lock files and last-run dirs. Same sanitization for both:
# '/' -> '_', anything outside [A-Za-z0-9_.-] -> '_'.
repo_slug_of() {
  local r="$1"
  ( close_lock_fds_in_child; printf '%s' "$r" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_' )
}


# Dispatch log + last-run state (same columns as opencode-exec.sh).
# State dir resolves dynamically so OPENCODE_EXEC_STATE overrides work even
# when the file was sourced before the override was exported.
dispatch_log_file() {
  local st="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
  printf '%s/dispatch-log.tsv' "$st"
}


log_dispatch() {
  local lane="$1" agent="$2" model="$3" variant="$4" ticket="$5" task_class="$6" reason="${7:-}"
  local vlog="${variant:-}"
  [ -z "$vlog" ] && vlog="-"
  local rlog
  rlog="$(close_lock_fds_in_child; printf '%s' "$reason" | tr '\t' ' ')"
  local logfile
  logfile="$(close_lock_fds_in_child; dispatch_log_file)"
  without_lock_fds mkdir -p "$(close_lock_fds_in_child; dirname "$logfile")"
  # Ledger rotation + ticket index (audit-p0 B8, ledger-lib.sh): append
  # under the dispatch-log flock; rotate by size BEFORE appending (fail
  # closed 64 on rotation failure); index best-effort after append.
  if ! ledger_lock_acquire "$logfile"; then
    echo "remote-opencode-exec: cannot lock dispatch ledger $logfile; refusing to log dispatch" >&2
    exit 64
  fi
  if [ ! -f "$logfile" ]; then
    printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\n' >"$logfile"
  fi
  if ! ledger_rotate_if_needed "$logfile" $'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir'; then
    echo "remote-opencode-exec: dispatch ledger rotation failed for $logfile; refusing to append to oversized unrotated ledger" >&2
    exit 64
  fi
  local ts_epoch ts_iso
  ts_epoch="$(close_lock_fds_in_child; date +%s)"
  ts_iso="$(close_lock_fds_in_child; date -u +%FT%TZ)"
  # repo = owner/repo of the target (col 10); dir empty for remote rows.
  # Redact via secret-registry.sh --all, fail closed like opencode-exec.sh
  # secret_redact_all: buffer to temp, never write the raw row on helper
  # failure or empty output for non-empty input. Absent tool = passthrough.
  local _row_tmp _redacted_tmp _rc=0
  _row_tmp="$(close_lock_fds_in_child; mktemp)" || { echo "remote-opencode-exec: secret redaction failed: cannot create temp file" >&2; exit 64; }
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$ts_epoch" "$ts_iso" "$lane" "$agent" "$model" "$vlog" "$ticket" "$task_class" "$rlog" "${REMOTE_LOG_REPO:-}" "" \
    >"$_row_tmp" || { without_lock_fds rm -f "$_row_tmp"; echo "remote-opencode-exec: secret redaction failed: cannot buffer log row" >&2; exit 64; }
  if [ -x "$SCRIPT_DIR/secret-registry.sh" ]; then
    _redacted_tmp="$(close_lock_fds_in_child; mktemp)" || { without_lock_fds rm -f "$_row_tmp"; echo "remote-opencode-exec: secret redaction failed: cannot create temp file" >&2; exit 64; }
    ( close_lock_fds_in_child; "$SCRIPT_DIR/secret-registry.sh" redact --all ) <"$_row_tmp" >"$_redacted_tmp" || _rc=$?
    if [ "$_rc" -ne 0 ] || { [ -s "$_row_tmp" ] && [ ! -s "$_redacted_tmp" ]; }; then
      without_lock_fds rm -f "$_row_tmp" "$_redacted_tmp"
      echo "remote-opencode-exec: secret redaction failed (helper exit $_rc); refusing to write dispatch log unredacted" >&2
      exit 64
    fi
    ( close_lock_fds_in_child; cat "$_redacted_tmp" ) >>"$logfile" || { without_lock_fds rm -f "$_row_tmp" "$_redacted_tmp"; echo "remote-opencode-exec: secret redaction failed: cannot write log row" >&2; exit 64; }
    ledger_index_upsert "$logfile" "$ticket" "$lane" "$ts_epoch" remote
    without_lock_fds rm -f "$_row_tmp" "$_redacted_tmp"
  else
    ( close_lock_fds_in_child; cat "$_row_tmp" ) >>"$logfile" || { without_lock_fds rm -f "$_row_tmp"; echo "remote-opencode-exec: cannot write log row" >&2; exit 64; }
    ledger_index_upsert "$logfile" "$ticket" "$lane" "$ts_epoch" remote
    without_lock_fds rm -f "$_row_tmp"
  fi
  ledger_lock_release
}


# Per-run outcome row (S2, remote): append one row to
# <state>/dispatch-outcomes.tsv in the SAME format as local
# opencode-exec.sh (ts_epoch ts_iso ticket lane repo rc head_sha;
# repo = owner/repo), so orchestrator-governor.sh evidence works for
# remote build runs too. Called only from remote-push.sh push-flow
# terminal points: rc=0 at push-verified success (head = pushed sha),
# rc=1 on blocked/push-fail (head = local clone HEAD when the clone is
# readable locally, else the helper-printed local sha for push-fail,
# else empty). Best-effort: never changes the caller's rc/flow.
log_outcome() {
  local ticket="${1:-}" lane="${2:-}" repo="${3:-}" rc="${4:-1}" head="${5:-}"
  local st="" f=""
  st="$(state_dir_of)"
  f="$st/dispatch-outcomes.tsv"
  without_lock_fds mkdir -p "$st" 2>/dev/null || return 0
  if [ ! -f "$f" ]; then
    printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n' >"$f" 2>/dev/null || return 0
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$(date +%s)" "$(date -u +%FT%TZ)" "$ticket" "$lane" "$repo" "$rc" "$head" \
    >>"$f" 2>/dev/null || true
  return 0
}


write_last_run() {
  local ticket="$1" sid="$2" lane="$3" agent="$4" model="$5" variant="$6" dir="$7" task_class="${8:-build}"
  local vlog="${variant:-}"
  [ -z "$vlog" ] && vlog="-"
  local st="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
  local slug tdir
  slug="$(close_lock_fds_in_child; repo_slug_of "$ticket")"
  tdir="$st/$slug"
  without_lock_fds mkdir -p "$tdir"
  printf 'lane=%s agent=%s model=%s variant=%s dir=%s ticket=%s session=%s task_class=%s\n' \
    "$lane" "$agent" "$model" "$vlog" "$dir" "$ticket" "$sid" "$task_class" \
    >"$tdir/last-run.txt"
}


# POST the model override after a session create. Never touches the
# session-create body. Exits 64 on a value without a slash.
set_session_model() {
  local sid="$1" m="$2" v="${3:-}"
  case "$m" in
    */*) ;;
    *) echo "remote-opencode-exec: --model needs providerID/id (got '$m')" >&2; exit 64 ;;
  esac
  local body
  body="$(close_lock_fds_in_child; model_body_of "$m" "$v")" || exit 64
  api_post "/api/session/$sid/model" "$body" 30 >/dev/null
}


send_prompt() {
  local sid="$1" text="$2"
  local body
  body="$(close_lock_fds_in_child; prompt_body_of "$text")"
  api_post "/api/session/$sid/prompt" "$body" 60 >/dev/null
}
