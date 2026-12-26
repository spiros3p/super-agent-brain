#!/usr/bin/env bash
# Run the daily/weekly platform digest as a dsh headless read-only session.
# The read-only permission preset denies writes; approval policy never prevents
# an unattended prompt from blocking.
set -euo pipefail

export SEARXNG_URL="${SEARXNG_URL:-http://searxng:8080}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
cd "$ROOT"

WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
DIGEST_TZ="${DIGEST_TZ:-UTC}"

AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/$WORKSPACE_SLUG"
SESSION_FILE="$STATE/digest-session"
OUT_DIR="$STATE/digests"
LOCK_FILE="$STATE/digest.lock"
PATCH="$ROOT/dsh/models/digest.yml"
PATCH_PROVIDER="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || echo opencode-go)"
PATCH_MODEL="$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || echo deepseek-v4.1-flash)"
PATCH_EFFORT="$(sed -n 's/^[[:space:]]*reasoningEffort:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || echo high)"
MODEL_LABEL="${PATCH_PROVIDER}/${PATCH_MODEL} ${PATCH_EFFORT} (dsh/models/digest.yml)"
DSH_BIN="${DSH_BIN:-$(command -v dsh || true)}"
if [ -z "$DSH_BIN" ] && [ -x /usr/local/bin/dsh ]; then
  DSH_BIN=/usr/local/bin/dsh
fi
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
SERVICES.md, PLATFORM.md.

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
trap 'rm -f "$TMP" "$ERR" "$TEXT_TMP"' EXIT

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
# OUT (IDEA-047); absent tool/registry leaves the text unchanged.
# Deliberate fail-open: if the redactor itself fails, warn loudly on stderr
# and proceed with the unredacted final text (digest never blocks on it).
if [ -x "$SCRIPT_DIR/secret-registry.sh" ]; then
  _redact_tmp="$(mktemp)"
  if "$SCRIPT_DIR/secret-registry.sh" redact --all <"$TEXT_TMP" >"$_redact_tmp"; then
    cat "$_redact_tmp" >"$TEXT_TMP"
  else
    echo "digest: WARNING: secret redaction failed for final text; proceeding unredacted (deliberate fail-open)" >&2
  fi
  rm -f "$_redact_tmp"
fi

if [[ "$FINAL_REASON" != "completed" || ! -s "$TEXT_TMP" ]]; then
  RAW="$OUT_DIR/${STAMP}-${MODE}.raw.jsonl"
  # Pipe the raw copy through the secret registry too (IDEA-047); plain cp
  # is the fallback when the tool is absent or redaction fails.
  # Deliberate fail-open: warn loudly on stderr, then fall back to plain cp.
  if [ -x "$SCRIPT_DIR/secret-registry.sh" ]; then
    if "$SCRIPT_DIR/secret-registry.sh" redact --all <"$TMP" >"$RAW"; then
      :
    else
      echo "digest: WARNING: secret redaction failed for raw copy; falling back to unredacted copy (deliberate fail-open)" >&2
      cp "$TMP" "$RAW"
    fi
  else
    cp "$TMP" "$RAW"
  fi
  echo "digest: no completed final text; raw output at $RAW" >&2
  exit 1
fi

OUT="$OUT_DIR/${STAMP}-${MODE}.md"
{
  echo "# ${WORKSPACE_SLUG} ${MODE} digest - ${NOW}"
  echo
  echo "Session: \`${SESSION:-unknown}\`  Model: \`${MODEL_LABEL}\`"
  echo
  cat "$TEXT_TMP"
} >"$OUT"

printf '%s\n' "$OUT"
cat "$OUT"
