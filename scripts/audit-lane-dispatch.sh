#!/usr/bin/env bash
# Audit flagship lane/model dispatches. Zero-token: awk + sort only, no models.
# Checks dispatch-log.tsv for:
#   1. flagship/architect without reason
#   2. flagship/architect task_class not architecture/planning/unknown
#   3. more than 2 flagship dispatches in any 24h window
# Exit 0 clean, 1 violations found, 2 usage/log error.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_ROOT="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
LOG="${1:-$STATE_ROOT/dispatch-log.tsv}"

if [ ! -f "$LOG" ]; then
  echo "audit-lane-dispatch: no log at $LOG; clean"
  exit 0
fi

BAD=0
TMP="$(mktemp /tmp/audit-lane-dispatch.XXXXXX)"
trap 'rm -f "$TMP"' EXIT INT TERM

# 1+2: per-row checks via awk (tab-separated, header ts_epoch ts_iso lane agent model variant ticket task_class reason)
awk -F'\t' '
NR==1 && $1=="ts_epoch" { next }
{
  lane=$3; model=$5; ticket=$7; tc=$8
  reason=$9
  for (i=10; i<=NF; i++) reason=reason "\t" $i
  r=reason; gsub(/^[ \t]+|[ \t]+$/, "", r)
  is_arch=(lane=="architect")
  is_flag=(index(tolower(model), "gemini-4-argon")>0)
  if ((is_arch || is_flag) && r=="") {
    printf "VIOLATION no-reason lane=%s model=%s ticket=%s task_class=%s\n", lane, model, ticket, tc
  }
  if ((is_arch || is_flag) && tc!="architecture" && tc!="planning" && tc!="unknown") {
    printf "VIOLATION flagship-task-class lane=%s model=%s ticket=%s task_class=%s\n", lane, model, ticket, tc
  }
}
' "$LOG" > "$TMP" || exit 2

if grep -q '^VIOLATION' "$TMP"; then
  cat "$TMP"
  BAD=1
fi

# 3: more than 2 flagship dispatches in any 24h window (epochs sorted)
EPOCHS="$(awk -F'\t' '
NR==1 && $1=="ts_epoch" { next }
index(tolower($5), "gemini-4-argon")>0 && $1 ~ /^[0-9]+$/ { print $1 }
' "$LOG" | sort -n)"

if [ -n "$EPOCHS" ]; then
  WINDOW_HIT="$(printf '%s\n' "$EPOCHS" | awk '
  { e[NR]=$1 }
  END {
    for (i=1; i<=NR; i++) {
      c=0
      for (j=i; j<=NR; j++) {
        if (e[j]-e[i] < 86400) c++
        else break
      }
      if (c>2) { print c; exit 0 }
    }
  }')"
  if [ -n "${WINDOW_HIT:-}" ]; then
    echo "VIOLATION flagship-burst: $WINDOW_HIT flagship dispatches inside one 24h window"
    BAD=1
  fi
fi

if [ "$BAD" = "1" ]; then
  exit 1
fi
echo "lane dispatch audit OK"
