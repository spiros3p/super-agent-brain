#!/usr/bin/env bash
# Run the daily/weekly platform digest as a dsh headless read-only session.
# The read-only permission preset denies writes; approval policy never prevents
# an unattended prompt from blocking.
set -euo pipefail

# SEARXNG_URL is env-only: unset stays unset (no host-local default baked
# in); hosts with a search service export it in their shell environment.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
# shellcheck source=dispatch-rules.sh
. "$SCRIPT_DIR/dispatch-rules.sh"
cd "$ROOT"

WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
DIGEST_TZ="${DIGEST_TZ:-UTC}"

AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/$WORKSPACE_SLUG"
SESSION_FILE="$STATE/digest-session"
OUT_DIR="$STATE/digests"
LOCK_FILE="$STATE/digest.lock"
PATCH="$ROOT/dsh/models/digest.yml"
# When digest.yml is unreadable, fields come from routing.json via
# dispatch-rules.sh getters: orchestrator provider / bare model id /
# variant (getters return empty on missing/malformed config; no
# built-in fallback defaults).
PATCH_PROVIDER="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || true)"
[ -n "$PATCH_PROVIDER" ] || PATCH_PROVIDER="$(dr_routing_orchestrator_provider)"
PATCH_MODEL="$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || true)"
[ -n "$PATCH_MODEL" ] || PATCH_MODEL="$(dr_routing_orchestrator_model_id)"
PATCH_EFFORT="$(sed -n 's/^[[:space:]]*reasoningEffort:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || true)"
[ -n "$PATCH_EFFORT" ] || PATCH_EFFORT="$(dr_routing_orchestrator_variant)"
MODEL_LABEL="${PATCH_PROVIDER}/${PATCH_MODEL} ${PATCH_EFFORT} (dsh/models/digest.yml)"
# PATH/env only: no hard-coded harness path fallback (audit-p0 A2).
DSH_BIN="${DSH_BIN:-$(command -v dsh || true)}"
MODE="daily"
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    daily|weekly) MODE="$arg" ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help)
      echo "usage: $0 [daily|weekly] [--dry-run]"
      exit 0
      ;;
    *)
      echo "digest: unknown argument: $arg" >&2
      exit 64
      ;;
  esac
done

load_key() {
  local name="$1" expr="$2" current="${!1:-}" value
  if [ -n "$current" ]; then
    return 0
  fi
  if [ ! -r "$AUTH_FILE" ]; then
    echo "digest: cannot read $AUTH_FILE" >&2
    exit 4
  fi
  value=$(jq -r "$expr // empty" "$AUTH_FILE")
  if [ -z "$value" ]; then
    echo "digest: no $name in $AUTH_FILE" >&2
    exit 4
  fi
  export "$name=$value"
}

if [ "$DRY_RUN" -eq 0 ]; then
  mkdir -p "$STATE" "$OUT_DIR"
  [ -n "$DSH_BIN" ] || { echo "digest: dsh not found in PATH" >&2; exit 4; }
  if [ "$PATCH_PROVIDER" = "opencode-go" ]; then
    load_key OPENCODE_GO_API_KEY '."opencode-go".key'
  elif [ "$PATCH_PROVIDER" = "nvidia" ]; then
    load_key NVIDIA_API_KEY '.nvidia.key'
  fi
fi

if [[ "$DRY_RUN" -eq 0 ]]; then
  exec 9>"$LOCK_FILE"
  if ! flock -w 900 9; then
    echo "digest: another digest is still running; skipping" >&2
    exit 0
  fi
fi

NOW="$(TZ="$DIGEST_TZ" date '+%Y-%m-%d %H:%M %Z')"
STAMP="$(TZ="$DIGEST_TZ" date '+%Y-%m-%d')"

PROMPT="$(cat <<EOF
You are the platform orchestrator for ${WORKSPACE_SLUG} running as a dsh headless
read-only session. Produce the ${MODE} digest for ${NOW} (${DIGEST_TZ}).
Read-only: do not edit files, do not run mutations, do not open PRs, do not
comment on GitHub.

The platform root is ${ROOT}. Read the brain in this order: INIT.md,
ORCHESTRATOR.md, ATTENTION.md, AUTONOMY.md, CHECKS.md, ROUTING.md,
PLATFORM.md (§Service index).

Then gather facts:
- Run ${ROOT}/scripts/quota-meter.sh and include the 5h/week/month table and
  any warn/critical status.
- Run git -C ${ROOT} status --short and git -C ${ROOT} log --oneline -10.
- Check crontab -l for the digest entries; if crontab is unavailable, say so.
- Check gh auth status; if gh is unavailable or unauthenticated, say so. Do
  not try to authenticate.
- Read ATTENTION.md and list every open item with its owner and blocking state.
- List checks that are enabled and due/overdue; do not run check actions.
- Run ${ROOT}/scripts/stuck-detect.sh and report any STUCK lines as active blockers.
- Read repo-queue.tsv under \$OPENCODE_EXEC_STATE (default ${ROOT}/.opencode-exec/): report per-repo queue depth + oldest-ticket age.
EOF
)"

if [[ "$MODE" == "weekly" ]]; then
  PROMPT+="$(cat <<EOF

Weekly additions:
- Roll up the week: merged PRs (gh pr list --state merged --limit 20, if gh is
  available), active blockers, and spend/usage projections.
- If dsh exposes session/token stats, include them; otherwise say so.
- Give at most three concrete suggestions for next week.
EOF
)"
else
  PROMPT+="$(cat <<EOF

Daily additions:
- State what ran, what parked, and the single most useful next action.
- Keep it under 40 lines.
EOF
)"
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "mode: $MODE"
  echo "model: $MODEL_LABEL"
  if [[ -s "$SESSION_FILE" ]]; then
    echo "session: $(cat "$SESSION_FILE")"
  else
    echo "session: (new; created on first real run)"
  fi
  echo "--- prompt ---"
  printf '%s\n' "$PROMPT"
  exit 0
fi

SESSION=""
if [[ -s "$SESSION_FILE" ]]; then
  SESSION="$(cat "$SESSION_FILE")"
fi

TMP="$(mktemp)"
ERR="$(mktemp)"
TEXT_TMP="$(mktemp)"
OUT_TMP=""
RAW_TMP=""
cleanup_digest_tmp() { rm -f "$TMP" "$ERR" "$TEXT_TMP" ${OUT_TMP:+"$OUT_TMP"} ${RAW_TMP:+"$RAW_TMP"}; }
trap cleanup_digest_tmp EXIT

run_dsh() {
  local create="$1"
  local -a args=("$DSH_BIN" --profile headless --patch "$PATCH" --json \
    --permission-mode read-only --approval-policy never)
  if [[ "$create" -eq 0 ]]; then
    args+=(--session-id "$SESSION")
  fi
  args+=("$PROMPT")
  timeout 900 "${args[@]}" >"$TMP" 2>"$ERR"
}

if [[ -n "$SESSION" ]]; then
  if ! run_dsh 0; then
    if grep -qiE 'session.*(not found|unknown|does not exist)|no stored session|SESSION_NOT_FOUND' "$ERR"; then
      rm -f "$SESSION_FILE"
      SESSION=""
      if ! run_dsh 1; then
        echo "digest: dsh failed; see $ERR" >&2
        cat "$ERR" >&2
        exit 1
      fi
    else
      echo "digest: dsh failed; see $ERR" >&2
      cat "$ERR" >&2
      exit 1
    fi
  fi
else
  if ! run_dsh 1; then
    echo "digest: dsh failed; see $ERR" >&2
    cat "$ERR" >&2
    exit 1
  fi
fi

NEW_SESSION="$(jq -r 'select(.type == "session") | .sessionId // empty' "$TMP" 2>/dev/null | head -n1 || true)"
if [[ -z "$SESSION" && -n "$NEW_SESSION" ]]; then
  SESSION="$NEW_SESSION"
  printf '%s\n' "$SESSION" >"$SESSION_FILE"
fi

FINAL_REASON="$(jq -r 'select(.type == "final") | .reason.kind // empty' "$TMP" 2>/dev/null | tail -n1 || true)"
jq -r 'select(.type == "final") | .text // empty' "$TMP" 2>/dev/null >"$TEXT_TMP" || true

# Redact registered secrets from the final text before it is composed into
# OUT (IDEA-047); absent tool/registry leaves the text unchanged (missing
# registry = passthrough per secret-registry contract).
# Fail-closed (audit-p0 A1, IDEA-063/P1-2): redactor failure — nonzero exit
# OR empty output for nonempty input (same detection as opencode-exec.sh
# secret_redact_all) — writes NO new digest: OUT is composed to a temp file
# and mv'd into place only after successful redaction (see below), a prior
# OUT (if any) stays untouched, temps are cleaned, exit is nonzero loud.
# An unredacted digest must never reach disk to keep the daily job alive.
if [ -x "$SCRIPT_DIR/secret-registry.sh" ]; then
  _redact_tmp="$(mktemp)"
  _redact_rc=0
  "$SCRIPT_DIR/secret-registry.sh" redact --all <"$TEXT_TMP" >"$_redact_tmp" || _redact_rc=$?
  if [ "$_redact_rc" -ne 0 ] || { [ -s "$TEXT_TMP" ] && [ ! -s "$_redact_tmp" ]; }; then
    echo "digest: FAIL: secret redaction failed for final text (helper exit $_redact_rc); refusing to write digest unredacted" >&2
    rm -f "$_redact_tmp"
    exit 1
  fi
  cat "$_redact_tmp" >"$TEXT_TMP"
  rm -f "$_redact_tmp"
fi

if [[ "$FINAL_REASON" != "completed" || ! -s "$TEXT_TMP" ]]; then
  RAW="$OUT_DIR/${STAMP}-${MODE}.raw.jsonl"
  # Pipe the raw copy through the secret registry too (IDEA-047); plain cp
  # only when the tool is absent. Fail-closed (audit-p0 A1): redaction
  # failure (nonzero OR empty-for-nonempty) writes NO raw copy (temp+mv
  # only on success; prior RAW untouched) and exits nonzero loud — the
  # cp-fallback unredacted copy is removed.
  if [ -x "$SCRIPT_DIR/secret-registry.sh" ]; then
    # Same-dir temp in $OUT_DIR (tracked by cleanup_digest_tmp): the mv
    # below is a same-filesystem atomic rename, never a cross-device
    # copy+unlink that truncates a prior RAW if interrupted.
    RAW_TMP="$(mktemp "$OUT_DIR/.digest-raw.XXXXXX")"
    _raw_rc=0
    "$SCRIPT_DIR/secret-registry.sh" redact --all <"$TMP" >"$RAW_TMP" || _raw_rc=$?
    if [ "$_raw_rc" -ne 0 ] || { [ -s "$TMP" ] && [ ! -s "$RAW_TMP" ]; }; then
      echo "digest: FAIL: secret redaction failed for raw copy (helper exit $_raw_rc); refusing to write raw copy unredacted" >&2
      rm -f "$RAW_TMP"
      RAW_TMP=""
      exit 1
    fi
    mv "$RAW_TMP" "$RAW"
    RAW_TMP=""
  else
    cp "$TMP" "$RAW"
  fi
  echo "digest: no completed final text; raw output at $RAW" >&2
  exit 1
fi

OUT="$OUT_DIR/${STAMP}-${MODE}.md"
OUT_TMP="$(mktemp "$OUT_DIR/.digest.XXXXXX")"
{
  echo "# ${WORKSPACE_SLUG} ${MODE} digest - ${NOW}"
  echo
  echo "Session: \`${SESSION:-unknown}\`  Model: \`${MODEL_LABEL}\`"
  echo
  cat "$TEXT_TMP"
} >"$OUT_TMP"
mv "$OUT_TMP" "$OUT"
OUT_TMP=""

printf '%s\n' "$OUT"
cat "$OUT"
