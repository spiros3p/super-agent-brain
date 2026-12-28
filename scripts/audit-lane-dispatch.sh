#!/usr/bin/env bash
# Audit flagship lane/model dispatches. Zero-token: awk + sort only, no models.
# Checks dispatch-log.tsv for:
#   1. flagship/architect without reason
#   2. flagship/architect task_class not architecture/planning/unknown
#   3. more than 2 flagship dispatches in any 24h window
# Exit 0 clean, 1 violations found, 2 usage/log error.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=dispatch-rules.sh
. "$SCRIPT_DIR/dispatch-rules.sh"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
STATE_ROOT="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
# Flagship patterns from routing.json (single home), lowercased |-joined
# for awk substring checks; dispatch-rules.sh getters return empty on
# missing/malformed config (no built-in fallback defaults — the checker
# fails closed on bad config).
FLAGSHIP_PATS="$(dr_routing_flagship_models | tr '[:upper:]' '[:lower:]' | tr ' ' '|')"
LOG=""; EXTRA_REPOS=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repos) EXTRA_REPOS="$EXTRA_REPOS ${2:?audit-lane-dispatch: --repos needs a value}"; shift 2 ;;
    --repos=*) EXTRA_REPOS="$EXTRA_REPOS ${1#--repos=}"; shift ;;
    -h|--help) echo "usage: audit-lane-dispatch.sh [log-path] [--repos \"owner/repo ...\"]"; exit 0 ;;
    --) shift; break ;;
    --*) echo "audit-lane-dispatch: unknown arg $1" >&2; exit 2 ;;
    *)
      if [ -z "$LOG" ]; then LOG="$1";
      else echo "audit-lane-dispatch: unknown arg $1" >&2; exit 2; fi
      shift ;;
  esac
done
for arg in "$@"; do
  if [ -z "$LOG" ]; then LOG="$arg";
  else echo "audit-lane-dispatch: unknown arg $arg" >&2; exit 2; fi
done
LOG="${LOG:-$STATE_ROOT/dispatch-log.tsv}"

BAD=0
PROV_INFRA=0
TMP="$(mktemp /tmp/audit-lane-dispatch.XXXXXX)"
PROV_OUT="$(mktemp /tmp/audit-pr-provenance-out.XXXXXX)"
PROV_ERR="$(mktemp /tmp/audit-pr-provenance-err.XXXXXX)"
trap 'rm -f "$TMP" "$PROV_OUT" "$PROV_ERR"' EXIT INT TERM

# Scan across rotations via ledger_rows (ledger-lib.sh, B8): current
# file plus .1.gz..3.gz generations in order.
HAVE_LOG=0
if [ -f "$LOG" ] || [ -f "$LOG.1.gz" ] || [ -f "$LOG.2.gz" ] || [ -f "$LOG.3.gz" ]; then
  HAVE_LOG=1
fi
if [ "$HAVE_LOG" = "0" ]; then
  echo "audit-lane-dispatch: no log at $LOG; lane checks skipped"
fi
if [ "$HAVE_LOG" = "1" ]; then

# 1+2: per-row checks via awk (tab-separated, header ts_epoch ts_iso lane agent model variant ticket task_class reason)
ledger_rows "$LOG" | awk -F'\t' -v flag_pats="$FLAGSHIP_PATS" '
function is_flag_model(m,   n, fp, i) {
  n = split(flag_pats, fp, "|")
  for (i = 1; i <= n; i++) if (fp[i] != "" && index(tolower(m), fp[i]) > 0) return 1
  return 0
}
NR==1 && $1=="ts_epoch" { next }
{
  lane=$3; model=$5; ticket=$7; tc=$8
  # Reason is col 9 ONLY: cols 10/11 are the optional repo/dir written by
  # opencode-exec.sh (audit #11). Joining them in made every new row look
  # reasoned and silently disabled the no-reason guard below. Writers
  # strip tabs from the reason, so col 9 is the whole reason.
  reason=$9
  r=reason; gsub(/^[ \t]+|[ \t]+$/, "", r)
  is_arch=(lane=="architect" || lane ~ /^architect-/)
  is_flag=is_flag_model(model)
  if ((is_arch || is_flag) && r=="") {
    printf "VIOLATION no-reason lane=%s model=%s ticket=%s task_class=%s\n", lane, model, ticket, tc
  }
  if ((is_arch || is_flag) && tc!="architecture" && tc!="planning" && tc!="unknown") {
    printf "VIOLATION flagship-task-class lane=%s model=%s ticket=%s task_class=%s\n", lane, model, ticket, tc
  }
}
' > "$TMP" || exit 2

if grep -q '^VIOLATION' "$TMP"; then
  cat "$TMP"
  BAD=1
fi

# 3: more than 2 flagship dispatches in any 24h window (epochs sorted)
EPOCHS="$(ledger_rows "$LOG" | awk -F'\t' -v flag_pats="$FLAGSHIP_PATS" '
function is_flag_model(m,   n, fp, i) {
  n = split(flag_pats, fp, "|")
  for (i = 1; i <= n; i++) if (fp[i] != "" && index(tolower(m), fp[i]) > 0) return 1
  return 0
}
NR==1 && $1=="ts_epoch" { next }
is_flag_model($5) && $1 ~ /^[0-9]+$/ { print $1 }
' | sort -n)"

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

fi # end: lane checks (skipped when the log is missing)

# 4: PR provenance: last 10 merged PRs per repo carry fail-closed footers.
# Runs only when repos are supplied via --repos or PROVENANCE_REPOS.
PROV_REPOS="${PROVENANCE_REPOS:-$EXTRA_REPOS}"
if [ -n "$(printf '%s' "$PROV_REPOS" | tr -d '[:space:]')" ]; then
  for prov_repo in $PROV_REPOS; do
    if "$ROOT/scripts/check-pr-provenance.sh" --last 10 "$prov_repo" >"$PROV_OUT" 2>"$PROV_ERR"; then
      :
    else
      code=$?
      if [ "$code" = "1" ]; then
        cat "$PROV_OUT"
        BAD=1
      elif [ "$code" = "2" ]; then
        echo "audit-lane-dispatch: PROVENANCE-SKIP $prov_repo (infra, exit 2)" >&2
        cat "$PROV_ERR" >&2 || true
        PROV_INFRA=1
      else
        echo "audit-lane-dispatch: PROVENANCE-SKIP $prov_repo (exit $code)" >&2
        cat "$PROV_ERR" >&2 || true
        PROV_INFRA=1
      fi
    fi
  done
fi

if [ "$BAD" = "1" ]; then
  exit 1
fi
if [ "${PROV_INFRA:-0}" = "1" ]; then
  exit 2
fi
echo "lane dispatch audit OK"
