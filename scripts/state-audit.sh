#!/usr/bin/env bash
# Zero-token state-dir self-audit (audit-p0 A3, IDEA-007 / CHECKS.md U14):
# flag drift in the load-bearing .opencode-exec/ governance state before it
# mints or blocks evidence. Read-only: prints findings, never mutates state
# (park-on-fail in CHECKS.md lifecycle terms is the orchestrator's call).
# Usage: state-audit.sh [--state-dir DIR] [--root DIR]
#   state dir: --state-dir > $STATE_AUDIT_STATE_DIR > $OPENCODE_EXEC_STATE
#              > <root>/.opencode-exec
#   root (lane files at <root>/opencode/models/): --root > $STATE_AUDIT_ROOT
#              > parent of scripts/
#   stale threshold days: $STATE_AUDIT_STALE_DAYS (default 7, non-negative int)
# Exit: 0 clean (absent state dir = fresh workspace, note printed),
#       1 findings, 2 usage/io error (fail-closed).
# State layout (from writers, not invented):
#   dispatch-log.tsv  ts_epoch ts_iso lane agent model variant ticket
#                     task_class reason repo dir risk (12 cols; legacy rows
#                     with 9-11 cols tolerated: trailing repo/dir/risk are
#                     optional per opencode-exec.sh writer comments)
#   repo-queue.tsv    repo ticket lane task-class status enqueued_epoch
#                     updated_epoch pid pump_starttime (9 cols; legacy
#                     8-col rows without pump_starttime tolerated, cf.
#                     repo-queue.sh header migration)
#   queue/<repo_slug>__<ticket>.{brief,args,blocked,parked,running};
#                     repo_slug replaces "/" with "__" (queue-lib.sh);
#                     .running sidecar: pid TAB starttime TAB job_id [TAB marker]
#                     (queue-supervisor.sh, sole writer)
#   *.lock            empty flock marker files (local.lock, repo-<slug>.lock,
#                     queue-pump.lock, queue.lock, verdicts.lock, ...);
#                     presence alone never means held, content is empty.
# Checks (finding kinds):
#   unknown-lane      dispatch-log data row lane with no
#                     opencode/models/<lane>.json under root (audited
#                     across retained generations .3.gz..current)
#   malformed-row     dispatch-log cols outside 9..12, repo-queue cols
#                     outside 8..9 or status outside
#                     queued|running|done|blocked (incl. empty)
#                     (blank lines and headers skipped)
#   stale-queue       queued|running row with enqueued_epoch older than the
#                     stale threshold; running row whose sidecar pid is dead
#                     (pid pinned to /proc starttime via queue-lib pid_alive;
#                     legacy rows without starttime fall back to
#                     zombie-aware kill -0; no sidecar -> queue row pid
#                     governs, same rule). One finding per row.
#   unresolvable-row  queued|running|blocked row missing its .brief/.args
#                     pair under queue/ (done rows expect no payload:
#                     finish deletes it), or a .brief/.args artifact whose
#                     prefix has no live (queued|running|blocked) row
#   orphan-lock       *.lock file in state root whose recorded pid (first
#                     content field, when numeric) is dead; or repo-<slug>.lock
#                     whose slug matches no repo-queue row (any status,
#                     slug matched as queue slug, exec slug, or raw repo),
#                     is not the platform repo, and is not a configured
#                     service dir in scripts/workspace.conf (raw dir or
#                     slug forms), and whose mtime is older than the
#                     stale threshold. Direct-dispatch repos and the
#                     platform repo legitimately hold such locks with
#                     no queue row, so they never flag by age alone.
#                     Per-repo locks (repo-*.lock above) and persistent
#                     pump/singleton markers (queue-pump, queue, verdicts,
#                     secrets, digest, jobs, ...) are persistent flock
#                     markers by design: never orphans by age or freeness.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${STATE_AUDIT_ROOT:-}"
STATE_DIR_ARG="${STATE_AUDIT_STATE_DIR:-}"

fail_usage() { echo "state-audit: FAIL: $*" >&2; exit 2; }

usage() {
  echo "usage: state-audit.sh [--state-dir DIR] [--root DIR]"
  echo "  state dir default: \$STATE_AUDIT_STATE_DIR or \$OPENCODE_EXEC_STATE or <root>/.opencode-exec"
  echo "  stale days: \$STATE_AUDIT_STALE_DAYS (default 7)"
  echo "Exit: 0 clean/absent, 1 findings, 2 usage/io error."
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --state-dir)
      [ "$#" -ge 2 ] || fail_usage "--state-dir needs a value"
      [ -n "$2" ] || fail_usage "--state-dir must not be empty"
      STATE_DIR_ARG="$2"; shift 2 ;;
    --state-dir=*)
      [ -n "${1#--state-dir=}" ] || fail_usage "--state-dir must not be empty"
      STATE_DIR_ARG="${1#--state-dir=}"; shift ;;
    --root)
      [ "$#" -ge 2 ] || fail_usage "--root needs a value"
      [ -n "$2" ] || fail_usage "--root must not be empty"
      ROOT="$2"; shift 2 ;;
    --root=*)
      [ -n "${1#--root=}" ] || fail_usage "--root must not be empty"
      ROOT="${1#--root=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) fail_usage "unknown argument: $1 (expected --state-dir DIR / --root DIR)" ;;
  esac
done
[ -n "$ROOT" ] || ROOT="$(dirname "$SCRIPT_DIR")"
[ -d "$ROOT" ] || fail_usage "root is not a directory: $ROOT"
[ -r "$ROOT" ] || fail_usage "root not readable: $ROOT"

STALE_DAYS="${STATE_AUDIT_STALE_DAYS:-7}"
case "$STALE_DAYS" in
  ''|*[!0-9]*) fail_usage "STATE_AUDIT_STALE_DAYS must be a non-negative integer (got: $STALE_DAYS)" ;;
esac
# 10# forces decimal: bare arithmetic reads 08 as an invalid octal (error,
#     010 as 8) when the env value carries leading zeros.
STALE_DAYS=$((10#$STALE_DAYS))

STATE="${STATE_DIR_ARG:-${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}}"
# Absent state dir = fresh workspace: nothing to audit, clean pass.
if [ ! -e "$STATE" ]; then
  echo "state-audit: state dir absent: nothing to audit ($STATE)"
  exit 0
fi
[ -d "$STATE" ] || fail_usage "state path is not a directory: $STATE"
if ! { [ -r "$STATE" ] && [ -x "$STATE" ]; }; then
  fail_usage "state dir not readable/searchable: $STATE"
fi
QDIR="$STATE/queue"
if [ -e "$QDIR" ]; then
  [ -d "$QDIR" ] || fail_usage "queue path is not a directory: $QDIR"
  if ! { [ -r "$QDIR" ] && [ -x "$QDIR" ]; }; then
    fail_usage "queue dir not readable/searchable: $QDIR"
  fi
fi

# Lane set from <root>/opencode/models/<lane>.json basenames.
MODELS_DIR="$ROOT/opencode/models"
[ -d "$MODELS_DIR" ] || fail_usage "no lane models dir (cannot resolve lanes): $MODELS_DIR"
[ -r "$SCRIPT_DIR/queue-lib.sh" ] || fail_usage "missing queue-lib.sh next to script: $SCRIPT_DIR"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/queue-lib.sh"

NOW="$(date +%s)"
THRESHOLD=$((NOW - STALE_DAYS * 86400))

FIND_TMP="$(mktemp "${TMPDIR:-/tmp}/state-audit.XXXXXX")"
LANES_TMP="$(mktemp "${TMPDIR:-/tmp}/state-audit-lanes.XXXXXX")"
QUEUE_TMP="$(mktemp "${TMPDIR:-/tmp}/state-audit-queue.XXXXXX")"
trap 'rm -f "$FIND_TMP" "$LANES_TMP" "$QUEUE_TMP"' EXIT INT TERM

report() { printf 'FINDING %s %s\n' "$1" "$2" >>"$FIND_TMP"; }

# --- unknown-lane + malformed dispatch-log ---------------------------------
shopt -s nullglob
lane_files=("$MODELS_DIR"/*.json)
shopt -u nullglob
[ "${#lane_files[@]}" -gt 0 ] || fail_usage "no lane files in $MODELS_DIR (cannot resolve lanes)"
for lf in "${lane_files[@]}"; do
  printf '%s\n' "$(basename "$lf" .json)" >>"$LANES_TMP"
done

# Audit every retained generation oldest-first (.3.gz .. .1.gz, current):
# rows rotated out of the current file by ledger-lib.sh must not pass
# clean, and a missing current file must not skip gz-only evidence.
# ledger_rows collapses generations (single header, no per-file line
# provenance), so findings here keep generation-aware file refs: the
# malformed-row filename is the generation basename and unknown-lane
# gains file=<basename> (current file keeps its bare dispatch-log.tsv).
DISPATCH_FILES=()
for _n in 3 2 1; do
  [ -e "$STATE/dispatch-log.tsv.$_n.gz" ] && DISPATCH_FILES+=("$STATE/dispatch-log.tsv.$_n.gz")
done
[ -e "$STATE/dispatch-log.tsv" ] && DISPATCH_FILES+=("$STATE/dispatch-log.tsv")
if [ "${#DISPATCH_FILES[@]}" -gt 0 ]; then
  for LOG_FILE in "${DISPATCH_FILES[@]}"; do
    if ! { [ -f "$LOG_FILE" ] && [ -r "$LOG_FILE" ]; }; then
      fail_usage "dispatch log not a readable file: $LOG_FILE"
    fi
    LOG_LABEL="$(basename "$LOG_FILE")"
    case "$LOG_FILE" in
      *.gz) LOG_READER="gzip -dc" ;;
      *) LOG_READER="cat" ;;
    esac
    # shellcheck disable=SC2086 # LOG_READER is a fixed two-word reader, no user input
    $LOG_READER "$LOG_FILE" 2>/dev/null | awk -F'\t' -v lanes_file="$LANES_TMP" -v label="$LOG_LABEL" '
      BEGIN { while ((getline l < lanes_file) > 0) lanes[l] = 1 }
      NR == 1 && $1 == "ts_epoch" { next }
      $0 == "" { next }
      NF < 9 || NF > 12 {
        printf "FINDING malformed-row %s line=%d cols=%d\n", label, NR, NF
        next
      }
      !($3 in lanes) {
        printf "FINDING unknown-lane lane=%s ticket=%s line=%d file=%s\n", $3, $7, NR, label
      }
    ' >>"$FIND_TMP" || fail_usage "cannot read dispatch log: $LOG_FILE"
  done
fi

# --- repo-queue: malformed, then per-row stale/unresolvable -----------------
QFILE="$STATE/repo-queue.tsv"
declare -A LIVE_PREFIX=()
declare -A REPO_SLUGS=()
if [ -e "$QFILE" ]; then
  if ! { [ -f "$QFILE" ] && [ -r "$QFILE" ]; }; then
    fail_usage "queue file not a readable file: $QFILE"
  fi
  awk -F'\t' '
    NR == 1 && $1 == "repo" { next }
    $0 == "" { next }
    NF < 8 || NF > 9 {
      printf "FINDING malformed-row repo-queue.tsv line=%d cols=%d\n", NR, NF
      next
    }
    $5 != "queued" && $5 != "running" && $5 != "done" && $5 != "blocked" {
      printf "FINDING malformed-row repo-queue.tsv line=%d cols=%d status=%s\n", NR, NF, $5
      next
    }
  ' "$QFILE" >>"$FIND_TMP" || fail_usage "cannot read queue file: $QFILE"
  # Re-emit only well-formed rows for the bash pass (awk above already
  # appended malformed findings; a second awk pass over the same file
  # keeps the TSV parsing in one place without splitting fields in bash).
  awk -F'\t' '
    NR == 1 && $1 == "repo" { next }
    $0 == "" { next }
    NF < 8 || NF > 9 { next }
    $5 != "queued" && $5 != "running" && $5 != "done" && $5 != "blocked" { next }
    {
      slug = $1; gsub(/\//, "__", slug)
      pid = ($8 == "" ? "-" : $8); ps = ($9 == "" ? "-" : $9)
      enq = ($6 == "" ? "-" : $6)
      printf "%s__%s\t%s\t%s\t%s\t%s\t%s\t%s\n", slug, $2, $1, $2, $5, enq, pid, ps
    }
  ' "$QFILE" >"$QUEUE_TMP" || fail_usage "cannot read queue file: $QFILE"
fi

pid_is_dead() { # <pid> <starttime-or-dash> -> 0 dead, 1 alive
  local pid="$1" start="${2:--}"
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
  if [ "$start" != "-" ] && [ -n "$start" ]; then
    if pid_alive "$pid" "$start"; then return 1; else return 0; fi
  fi
  kill -0 "$pid" 2>/dev/null || return 0
  local line state
  line="$(proc_state_start "$pid" 2>/dev/null || true)"
  state="${line%% *}"
  [ "$state" = "Z" ] && return 0
  return 1
}

exec_slug_of() { # <repo> -> opencode-exec.sh repo_slug shape
  if [ "$1" = "platform" ]; then
    printf 'platform'
  else
    printf '%s' "$1" | sed -e 's|/|_|g' -e 's|[^A-Za-z0-9_.-]|_|g'
  fi
}

while IFS=$'\t' read -r prefix repo ticket status enq pid pstart || [ -n "${prefix:-}" ]; do
  [ -n "${prefix:-}" ] || continue
  REPO_SLUGS["$(exec_slug_of "$repo")"]=1
  REPO_SLUGS["$repo"]=1
  qslug="$(printf '%s' "$repo" | sed 's|/|__|g')"
  REPO_SLUGS["$qslug"]=1
  case "$status" in
    queued|running|blocked) LIVE_PREFIX["$prefix"]=1 ;;
  esac

  # stale-queue (queued|running only; done/blocked are settled states)
  if [ "$status" = "queued" ] || [ "$status" = "running" ]; then
    reasons=""
    if [[ "$enq" =~ ^[0-9]+$ ]] && [ "$enq" -lt "$THRESHOLD" ]; then
      reasons="age"
    fi
    if [ "$status" = "running" ]; then
      dead=""
      sidecar="$QDIR/$prefix.running"
      if [ -f "$sidecar" ]; then
        spid=""; sstart="-"
        IFS=$'\t' read -r spid sstart _sjob _smarker <"$sidecar" || true
        [ -n "$sstart" ] || sstart="-"
        if pid_is_dead "${spid:-}" "$sstart"; then dead="dead-sidecar-pid=${spid:-none}"; fi
      elif pid_is_dead "$pid" "$pstart"; then
        dead="dead-pid=${pid:-none}"
      fi
      if [ -n "$dead" ]; then
        reasons="${reasons:+$reasons,}$dead"
      fi
    fi
    if [ -n "$reasons" ]; then
      report "stale-queue" "repo=$repo ticket=$ticket status=$status enqueued_epoch=$enq stale_days=$STALE_DAYS reason=$reasons"
    fi
  fi

  # unresolvable-row: live rows must carry their brief+args payload pair
  case "$status" in
    queued|running|blocked)
      missing=""
      [ -f "$QDIR/$prefix.brief" ] || missing="brief"
      [ -f "$QDIR/$prefix.args" ] || missing="${missing:+$missing,}args"
      if [ -n "$missing" ]; then
        report "unresolvable-row" "repo=$repo ticket=$ticket status=$status missing=$missing"
      fi
      ;;
  esac
done <"$QUEUE_TMP"

# --- orphan artifacts: .brief/.args with no live queue row ------------------
shopt -s nullglob
queue_artifacts=("$QDIR"/*.brief "$QDIR"/*.args)
shopt -u nullglob
for art in "${queue_artifacts[@]}"; do
  [ -f "$art" ] || continue
  base="$(basename "$art")"
  aprefix="${base%.*}"
  if [ -z "${LIVE_PREFIX[$aprefix]:-}" ]; then
    report "unresolvable-row" "artifact=$base (no live queue row)"
  fi
done

# --- orphan-lock -------------------------------------------------------------
mtime_of() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo "$NOW"; }

# Lock exemptions beyond queue rows (REPO_SLUGS from the queue pass):
# the platform repo and configured service dirs (scripts/workspace.conf
# dir column, non-comment <dir>|<remote> lines) hold repo locks via
# direct dispatch with no queue row; match raw dir and slug forms.
REPO_SLUGS["platform"]=1
CONF_FILE="$ROOT/scripts/workspace.conf"
if [ -r "$CONF_FILE" ]; then
  while IFS= read -r sdir || [ -n "${sdir:-}" ]; do
    [ -n "$sdir" ] || continue
    REPO_SLUGS["$sdir"]=1
    REPO_SLUGS["$(exec_slug_of "$sdir")"]=1
    REPO_SLUGS["$(printf '%s' "$sdir" | sed 's|/|__|g')"]=1
  done < <(awk -F'|' 'NF >= 2 && $1 !~ /^[[:space:]]*#/ { d=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", d); if (d != "") print d }' "$CONF_FILE")
fi

shopt -s nullglob
lock_files=("$STATE"/*.lock)
shopt -u nullglob
for lf in "${lock_files[@]}"; do
  [ -f "$lf" ] || continue
  base="$(basename "$lf")"
  # Recorded-pid locks (none in-tree today; flock markers are empty):
  # a dead recorded pid is an orphan whatever the lock name.
  cpid=""; cstart="-"
  IFS=$'\t' read -r cpid cstart < <(head -n 1 "$lf" 2>/dev/null || true) || true
  if [[ "${cpid:-}" =~ ^[1-9][0-9]*$ ]]; then
    [ -n "$cstart" ] || cstart="-"
    if pid_is_dead "$cpid" "$cstart"; then
      report "orphan-lock" "file=$base reason=dead-pid pid=$cpid"
    fi
    continue
  fi
  case "$base" in
    repo-*.lock)
      lslug="${base#repo-}"; lslug="${lslug%.lock}"
      if [ -z "${REPO_SLUGS[$lslug]:-}" ]; then
        lmtime="$(mtime_of "$lf")"
        case "$lmtime" in (''|*[!0-9]*) lmtime="$NOW" ;; esac
        if [ "$lmtime" -lt "$THRESHOLD" ]; then
          report "orphan-lock" "file=$base reason=no-queue-row slug=$lslug stale_days=$STALE_DAYS"
        fi
      fi
      ;;
    *)
      : # persistent pump/per-repo flock marker: never orphan by age
      ;;
  esac
done

findings="$(wc -l <"$FIND_TMP" | tr -d ' ')"
if [ "$findings" -gt 0 ]; then
  cat "$FIND_TMP"
  echo "state-audit: $findings finding(s) in $STATE"
  exit 1
fi
echo "state-audit: OK (0 findings)"
exit 0
