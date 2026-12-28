#!/usr/bin/env bash
# Detect stuck dispatches in dispatch-log.tsv. Zero-token: awk only, no models.
# Flags any ticket+lane+repo triple repeated >= threshold times in the last
# window data rows (defaults: window 20, threshold 3). Repo is col 10,
# empty on legacy 9-col rows.
# Exit 0 clean (incl. missing/header-only log: nothing dispatched yet),
# 1 stuck pair(s) found (one STUCK line per pair on stdout), 2 usage error.
# shortcut: thresholds are heuristic (SDK repeat-minimums 3-4), upgrade when real stuck patterns need finer signals.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
STATE_ROOT="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
LOG=""
WINDOW=20
THRESHOLD=3

bad_value() { # <flag> <value>
  echo "stuck-detect: $1 must be a positive integer: $2" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --window)
      [ "$#" -ge 2 ] || { echo "stuck-detect: --window needs a value" >&2; exit 2; }
      WINDOW="$2"; shift 2 ;;
    --window=*) WINDOW="${1#--window=}"; shift ;;
    --threshold)
      [ "$#" -ge 2 ] || { echo "stuck-detect: --threshold needs a value" >&2; exit 2; }
      THRESHOLD="$2"; shift 2 ;;
    --threshold=*) THRESHOLD="${1#--threshold=}"; shift ;;
    -h|--help) echo "usage: stuck-detect.sh [log-path] [--window N] [--threshold N]"; exit 0 ;;
    --) shift; break ;;
    --*) echo "stuck-detect: unknown arg $1" >&2; exit 2 ;;
    *)
      if [ -z "$LOG" ]; then LOG="$1";
      else echo "stuck-detect: unknown arg $1" >&2; exit 2; fi
      shift ;;
  esac
done
for arg in "$@"; do
  if [ -z "$LOG" ]; then LOG="$arg";
  else echo "stuck-detect: unknown arg $arg" >&2; exit 2; fi
done

case "$WINDOW" in
  ''|*[!0-9]*) bad_value --window "$WINDOW" ;;
esac
case "$THRESHOLD" in
  ''|*[!0-9]*) bad_value --threshold "$THRESHOLD" ;;
esac
[ "$WINDOW" -gt 0 ] || bad_value --window "$WINDOW"
[ "$THRESHOLD" -gt 0 ] || bad_value --threshold "$THRESHOLD"

LOG="${LOG:-$STATE_ROOT/dispatch-log.tsv}"

# Nothing dispatched yet must never block a first run. Window scan
# reads across rotations via ledger_rows (ledger-lib.sh, B8): last-N
# rows in chronological generation order.
if [ ! -f "$LOG" ] && [ ! -f "$LOG.1.gz" ] && [ ! -f "$LOG.2.gz" ] && [ ! -f "$LOG.3.gz" ]; then
  exit 0
fi

rc=0
out="$(ledger_rows "$LOG" | awk -F'\t' -v window="$WINDOW" -v threshold="$THRESHOLD" '
NR==1 && $1=="ts_epoch" { next }
NF==0 { next }
{
  if ($3=="" || $7=="") next
  n++
  repo=$10
  key=$7 SUBSEP $3 SUBSEP repo
  idx=(n-1) % window
  if (n > window) {
    old=ring[idx]
    if (--count[old] <= 0) delete count[old]
  }
  ring[idx]=key
  count[key]++
}
END {
  found=0
  for (k in count) {
    if (count[k] >= threshold) {
      split(k, p, SUBSEP)
      if (p[3] != "") {
        printf "STUCK ticket=%s lane=%s count=%d window=%d repo=%s\n", p[1], p[2], count[k], window, p[3]
      } else {
        printf "STUCK ticket=%s lane=%s count=%d window=%d\n", p[1], p[2], count[k], window
      }
      found=1
    }
  }
  exit (found ? 1 : 0)
}
')" || rc=$?

if [ -n "$out" ]; then
  printf '%s\n' "$out" | sort
fi
exit "$rc"
