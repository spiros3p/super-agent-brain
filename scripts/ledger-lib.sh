#!/usr/bin/env bash
# ledger-lib.sh - dispatch-ledger rotation + ticket index (audit-p0 B8,
# IDEA-066/P1-5 PF3). Single home for the two append-only ledgers that
# share <state>/dispatch-log.tsv: opencode-exec.sh (12 cols, +risk) and
# remote-opencode-exec.sh via remote-payload.sh log_dispatch (11 cols).
# Sourced by both writers and by the lane-check readers; sourcing defines
# functions only (no side effects). repo-queue.tsv is NOT rotated here.
#
# Rotation (writers, before append, under ledger_lock_acquire):
#   LEDGER_ROTATE_BYTES (default 5242880 = 5MiB; digits only, leading
#   zeros decimal-normalized; set-but-invalid fails closed). When the
#   current file is larger, generations shift .1.gz -> .2.gz -> .3.gz
#   (oldest dropped), current is gzipped to .1.gz, and a fresh ledger
#   with the writer's own header is started. Rotation failure returns
#   nonzero and the writer dies BEFORE appending: never append to an
#   oversized unrotated ledger silently, and the current append always
#   lands in the fresh file after a successful rotation.
#
# Ticket index (best-effort acceleration cache, never gates evidence):
#   <state>/ledger-index.sqlite3, dispatch_rows(ticket TEXT, lane TEXT,
#   ts_epoch INTEGER, source TEXT) with source in {local,remote} and an
#   index on ticket. Writers upsert one row per append when the sqlite3
#   CLI is present; when absent the upsert is a silent no-op (documented
#   degradation). Update failure (locked/corrupt db) warns on stderr and
#   the ledger append still succeeds.
#
# Readers (index-first, full-scan fallback, identical answers within
# retained generations):
#   ledger_has_ticket / ledger_has_review / ledger_has_role_lane return
#   an index hit immediately; on miss/unavailable (no sqlite3, no db,
#   query error, stale index) they fall back to ledger_rows, which
#   prints header+rows across current + .1.gz..3.gz in chronological
#   order. ledger_latest_role_lane_ok always scans (latest-builder
#   semantics are order-based, not an existence lookup) via ledger_rows.
#   Known asymmetry: the index remembers rows dropped past .3.gz as
#   historical evidence, while the scan fallback sees only retained
#   generations; parity is guaranteed within retention.

ledger_rotate_threshold() { # prints normalized threshold; nonzero + stderr when LEDGER_ROTATE_BYTES is set but invalid
  local v="${LEDGER_ROTATE_BYTES:-5242880}"
  case "$v" in
    ''|*[!0-9]*)
      echo "ledger-lib: ERROR: LEDGER_ROTATE_BYTES must be a non-negative integer (got: $v); refusing fail-closed" >&2
      return 1 ;;
  esac
  while case "$v" in 0?*) true ;; *) false ;; esac; do v="${v#0}"; done
  [ -n "$v" ] || v=0
  printf '%s\n' "$v"
}

ledger_rotate_if_needed() { # <file> <header>: rotate when size > threshold; nonzero on failure (caller dies before append)
  local file="$1" header="$2" threshold size tmpgz
  threshold="$(ledger_rotate_threshold)" || return 1
  [ -f "$file" ] || return 0
  size="$(wc -c <"$file" | tr -d '[:space:]')" || return 1
  case "$size" in ''|*[!0-9]*) echo "ledger-lib: ERROR: cannot size ledger $file; refusing append" >&2; return 1 ;; esac
  [ "$size" -gt "$threshold" ] || return 0
  command -v gzip >/dev/null 2>&1 || { echo "ledger-lib: ERROR: gzip missing; cannot rotate ledger $file; refusing append" >&2; return 1; }
  tmpgz="$(mktemp "${file}.rotate.XXXXXX")" || { echo "ledger-lib: ERROR: cannot create rotation temp for $file; refusing append" >&2; return 1; }
  gzip -c "$file" >"$tmpgz" || { rm -f "$tmpgz"; echo "ledger-lib: ERROR: gzip of ledger $file failed; refusing append" >&2; return 1; }
  rm -f "${file}.3.gz" || { rm -f "$tmpgz"; echo "ledger-lib: ERROR: cannot drop oldest ledger generation for $file; refusing append" >&2; return 1; }
  if [ -f "${file}.2.gz" ]; then
    mv "${file}.2.gz" "${file}.3.gz" || { rm -f "$tmpgz"; echo "ledger-lib: ERROR: cannot shift ledger generations for $file; refusing append" >&2; return 1; }
  fi
  if [ -f "${file}.1.gz" ]; then
    mv "${file}.1.gz" "${file}.2.gz" || { rm -f "$tmpgz"; echo "ledger-lib: ERROR: cannot shift ledger generations for $file; refusing append" >&2; return 1; }
  fi
  mv "$tmpgz" "${file}.1.gz" || { rm -f "$tmpgz"; echo "ledger-lib: ERROR: cannot install rotated ledger $file; refusing append" >&2; return 1; }
  printf '%s\n' "$header" >"$file" || { echo "ledger-lib: ERROR: cannot start fresh ledger $file after rotation; refusing append" >&2; return 1; }
  return 0
}

LEDGER_LOCK_FD=""
ledger_lock_acquire() { # <logfile>: flock <dir>/dispatch-log.lock (bash fd); nonzero on failure. Non-bash shells proceed unlocked.
  local lockfile
  case "${BASH_VERSION:-}" in '') return 0 ;; esac
  lockfile="$(dirname "$1")/dispatch-log.lock"
  command -v flock >/dev/null 2>&1 || { echo "ledger-lib: ERROR: missing flock (util-linux); cannot lock ledger $1" >&2; return 1; }
  exec {LEDGER_LOCK_FD}>"$lockfile" || return 1
  if ! flock "$LEDGER_LOCK_FD"; then
    exec {LEDGER_LOCK_FD}>&-
    LEDGER_LOCK_FD=""
    echo "ledger-lib: ERROR: cannot flock ledger lock $lockfile; refusing append" >&2
    return 1
  fi
  return 0
}

ledger_lock_release() {
  case "${BASH_VERSION:-}" in '') return 0 ;; esac
  if [ -n "${LEDGER_LOCK_FD:-}" ]; then
    exec {LEDGER_LOCK_FD}>&-
    LEDGER_LOCK_FD=""
  fi
  return 0
}

ledger_index_db_for() { # <logfile>: <dir>/ledger-index.sqlite3
  printf '%s/ledger-index.sqlite3\n' "$(dirname "$1")"
}

_ledger_sql_escape() { # <value>: single-quote doubled for SQL literals
  printf '%s' "$1" | sed "s/'/''/g"
}

ledger_index_upsert() { # <log> <ticket> <lane> <ts_epoch> <source>: best-effort; silent no-op without sqlite3, WARN-only on failure
  command -v sqlite3 >/dev/null 2>&1 || return 0
  local db sql ts_esc ticket_esc lane_esc source_esc
  db="$(ledger_index_db_for "$1")"
  case "${4:-}" in ''|*[!0-9]*) ts_esc=0 ;; *) ts_esc="$4" ;; esac
  while case "$ts_esc" in 0?*) true ;; *) false ;; esac; do ts_esc="${ts_esc#0}"; done
  [ -n "$ts_esc" ] || ts_esc=0
  ticket_esc="$(_ledger_sql_escape "${2:-}")"
  lane_esc="$(_ledger_sql_escape "${3:-}")"
  source_esc="$(_ledger_sql_escape "${5:-}")"
  sql="CREATE TABLE IF NOT EXISTS dispatch_rows(ticket TEXT, lane TEXT, ts_epoch INTEGER, source TEXT); CREATE INDEX IF NOT EXISTS idx_dispatch_rows_ticket ON dispatch_rows(ticket); INSERT INTO dispatch_rows(ticket, lane, ts_epoch, source) VALUES('${ticket_esc}', '${lane_esc}', ${ts_esc}, '${source_esc}');"
  if ! sqlite3 "$db" "$sql" >/dev/null 2>&1; then
    echo "ledger-lib: WARN: ticket index update failed (db=$db ticket=${2:-}); ledger append unaffected" >&2
  fi
  return 0
}

_ledger_index_query() { # <log> <where>: 0 hit, 1 miss, 2 unavailable (no sqlite3/db/query error)
  command -v sqlite3 >/dev/null 2>&1 || return 2
  local db out
  db="$(ledger_index_db_for "$1")"
  [ -f "$db" ] || return 2
  out="$(sqlite3 "$db" "SELECT 1 FROM dispatch_rows WHERE $2 LIMIT 1;" 2>/dev/null)" || return 2
  [ -n "$out" ]
}

ledger_index_has_ticket() { # <log> <ticket>
  _ledger_index_query "$1" "ticket='$(_ledger_sql_escape "${2:-}")'"
}

ledger_index_has_review() { # <log> <ticket>
  _ledger_index_query "$1" "ticket='$(_ledger_sql_escape "${2:-}")' AND lane IN ('review', 'review-fallback')"
}

ledger_index_has_role_lane() { # <log> <ticket> <role>
  local cond=""
  case "${3:-}" in
    build) cond="lane IN ('build', 'build-fallback')" ;;
    designer) cond="(lane = 'designer' OR lane LIKE 'designer-%')" ;;
    tester) cond="(lane = 'tester' OR lane LIKE 'tester-%')" ;;
    *) return 1 ;;
  esac
  _ledger_index_query "$1" "ticket='$(_ledger_sql_escape "${2:-}")' AND ${cond}"
}

ledger_rows() { # <file>: header+rows across .3.gz/.2.gz/.1.gz/current in order, single header; nonzero when nothing readable
  local file="$1" tmp raw="" n rc=0
  tmp="$(mktemp)" || return 1
  for n in 3 2 1; do
    if [ -f "${file}.${n}.gz" ]; then
      raw=1
      gzip -dc "${file}.${n}.gz" >>"$tmp" 2>/dev/null || rc=1
    fi
  done
  if [ -f "$file" ]; then
    raw=1
    cat "$file" >>"$tmp" 2>/dev/null || rc=1
  fi
  if [ -z "$raw" ]; then rm -f "$tmp"; return 1; fi
  awk 'NR==1 { print; next } $1=="ts_epoch" && $2=="ts_iso" { next } { print }' "$tmp" || rc=1
  rm -f "$tmp"
  return "$rc"
}

ledger_has_ticket() { # <log> <ticket>: index hit, else full-scan fallback
  [ -n "${2:-}" ] || return 1
  if ledger_index_has_ticket "$1" "$2"; then return 0; fi
  local tmp rc=0
  tmp="$(mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  awk -F'\t' -v t="$2" 'NR==1 && $1=="ts_epoch" { next } $7==t { found=1 } END { exit !found }' "$tmp" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

ledger_has_review() { # <log> <ticket>: review|review-fallback row exists
  [ -n "${2:-}" ] || return 1
  if ledger_index_has_review "$1" "$2"; then return 0; fi
  local tmp rc=0
  tmp="$(mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  awk -F'\t' -v t="$2" 'NR==1 && $1=="ts_epoch" { next } ($3=="review" || $3=="review-fallback") && $7==t { found=1 } END { exit !found }' "$tmp" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

ledger_has_role_lane() { # <log> <ticket> <role>: build|designer|tester lane row exists
  case "${3:-}" in build|designer|tester) ;; *) return 1 ;; esac
  [ -n "${2:-}" ] || return 1
  if ledger_index_has_role_lane "$1" "$2" "$3"; then return 0; fi
  local tmp rc=0
  tmp="$(mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  awk -F'\t' -v t="$2" -v r="$3" '
    NR==1 && $1=="ts_epoch" { next }
    $7 != t { next }
    (r=="designer" && $3 ~ /^designer(-|$)/) ||
    (r=="tester" && $3 ~ /^tester(-|$)/) ||
    (r=="build" && ($3=="build" || $3=="build-fallback")) { found=1 }
    END { exit !found }
  ' "$tmp" || rc=$?
  rm -f "$tmp"
  return "$rc"
}

ledger_latest_role_lane_ok() { # <log> <ticket> <role>: most recent builder-lane dispatch belongs to <role> (scan-only: order semantics)
  case "${3:-}" in build|designer|tester) ;; *) return 1 ;; esac
  [ -n "${2:-}" ] || return 1
  local tmp rc=0
  tmp="$(mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  awk -F'\t' -v t="$2" -v r="$3" '
    NR==1 && $1=="ts_epoch" { next }
    {
      if ($7 != t) next
      if ($3 ~ /^designer(-|$)/) last="designer"
      else if ($3 ~ /^tester(-|$)/) last="tester"
      else if ($3=="build" || $3=="build-fallback") last="build"
    }
    END { exit !(last==r) }
  ' "$tmp" || rc=$?
  rm -f "$tmp"
  return "$rc"
}
