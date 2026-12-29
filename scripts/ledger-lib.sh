#!/usr/bin/env bash
# ledger-lib.sh - dispatch-ledger rotation + ticket index (audit-p0 B8,
# IDEA-066/P1-5 PF3). Single home for the append-only dispatch ledger at
# <state>/dispatch-log.tsv: opencode-exec.sh (12 cols, +risk; local writer only).
# Historical 11-col rows from the deleted writer remain readable.
# Sourced by the writer and by the lane-check readers; sourcing defines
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
#   ts_epoch INTEGER, source TEXT) with source local, a
#   UNIQUE constraint on (ticket, lane, ts_epoch, source) and an index
#   on ticket. Writers upsert one row per append (INSERT OR IGNORE, so
#   a repeated identical append is a no-op) when the sqlite3 CLI is
#   present; when absent the upsert is a silent no-op (documented
#   degradation). Update failure (locked/corrupt db) warns on stderr and
#   the ledger append still succeeds. On rotation, when the oldest
#   generation (.3.gz) drops, index rows whose tuple exists only in the
#   dropped generation are pruned (best-effort, WARN-only on failure).
#
# Readers (index-first, full-scan fallback, identical answers within
# retained generations):
#   ledger_has_ticket / ledger_has_review / ledger_has_role_lane return
#   an index hit immediately; on miss/unavailable (no sqlite3, no db,
#   query error, stale index) they fall back to ledger_rows, which
#   prints header+rows across current + .1.gz..3.gz in chronological
#   order. ledger_latest_role_lane_ok always scans (latest-builder
#   semantics are order-based, not an existence lookup) via ledger_rows.
#   Parity is guaranteed within retention (current + .1.gz..3.gz): the
#   index is pruned on rotation when the oldest generation drops, so
#   index and scan agree on the retained set.
#
# Lock-FD discipline: every external command spawned by these helpers
# (rotation, indexing, pruning, generation scans, and the flock
# acquisition child) runs in a subshell that closes the known lock fds
# first (ledger_close_lock_fds), so a slow/hung child (gzip, sqlite3,
# sleep stubs, ...) can never keep a lock alive past its parent's
# death. Every command substitution likewise starts with
# ledger_close_lock_fds: the substitution shell itself inherits the
# lock fds and waits for its inner command, so closing only in a
# nested subshell would still leak the locks via that waiting shell.
# The flock acquisition child keeps LEDGER_LOCK_FD open (it locks via
# that fd) but closes the other known lock fds.

ledger_close_lock_fds() { # close known lock fds in the CURRENT (sub)shell only; parent keeps its own
  local _fd
  for _fd in "${LEDGER_LOCK_FD:-}" "${REPO_LOCK_FD:-}"; do
    case "$_fd" in ''|0|1|2|*[!0-9]*) continue ;; esac
    eval "exec ${_fd}>&-" 2>/dev/null || true
  done
  return 0
}

ledger_close_other_lock_fds() { # like ledger_close_lock_fds, but keep LEDGER_LOCK_FD (flock child locks via it)
  local _fd
  for _fd in "${REPO_LOCK_FD:-}"; do
    case "$_fd" in ''|0|1|2|*[!0-9]*) continue ;; esac
    eval "exec ${_fd}>&-" 2>/dev/null || true
  done
  return 0
}

_ledger_without_lock_fds() { ( ledger_close_lock_fds; "$@" ); }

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
  local file="$1" header="$2" threshold size tmpgz dropped_tmp=""
  threshold="$( ledger_close_lock_fds; ledger_rotate_threshold )" || return 1
  [ -f "$file" ] || return 0
  size="$( ledger_close_lock_fds; wc -c <"$file" | tr -d '[:space:]' )" || return 1
  case "$size" in ''|*[!0-9]*) echo "ledger-lib: ERROR: cannot size ledger $file; refusing append" >&2; return 1 ;; esac
  [ "$size" -gt "$threshold" ] || return 0
  command -v gzip >/dev/null 2>&1 || { echo "ledger-lib: ERROR: gzip missing; cannot rotate ledger $file; refusing append" >&2; return 1; }
  tmpgz="$( ledger_close_lock_fds; mktemp "${file}.rotate.XXXXXX")" || { echo "ledger-lib: ERROR: cannot create rotation temp for $file; refusing append" >&2; return 1; }
  _ledger_without_lock_fds gzip -c "$file" >"$tmpgz" || { _ledger_without_lock_fds rm -f "$tmpgz"; echo "ledger-lib: ERROR: gzip of ledger $file failed; refusing append" >&2; return 1; }
  # Capture the oldest generation's rows before it drops, so the index
  # can be pruned of tuples that exist only there (best-effort: a
  # capture failure warns and skips the prune, never blocks rotation).
  if [ -f "${file}.3.gz" ]; then
    dropped_tmp="$( ledger_close_lock_fds; mktemp "${file}.dropped.XXXXXX")" || dropped_tmp=""
    if [ -n "$dropped_tmp" ]; then
      _ledger_without_lock_fds gzip -dc "${file}.3.gz" >"$dropped_tmp" 2>/dev/null \
        || { _ledger_without_lock_fds rm -f "$dropped_tmp"; dropped_tmp=""; echo "ledger-lib: WARN: cannot read dropped ledger generation ${file}.3.gz; ticket index prune skipped" >&2; }
    fi
  fi
  _ledger_without_lock_fds rm -f "${file}.3.gz" || { _ledger_without_lock_fds rm -f "$tmpgz" ${dropped_tmp:+"$dropped_tmp"}; echo "ledger-lib: ERROR: cannot drop oldest ledger generation for $file; refusing append" >&2; return 1; }
  if [ -f "${file}.2.gz" ]; then
    _ledger_without_lock_fds mv "${file}.2.gz" "${file}.3.gz" || { _ledger_without_lock_fds rm -f "$tmpgz" ${dropped_tmp:+"$dropped_tmp"}; echo "ledger-lib: ERROR: cannot shift ledger generations for $file; refusing append" >&2; return 1; }
  fi
  if [ -f "${file}.1.gz" ]; then
    _ledger_without_lock_fds mv "${file}.1.gz" "${file}.2.gz" || { _ledger_without_lock_fds rm -f "$tmpgz" ${dropped_tmp:+"$dropped_tmp"}; echo "ledger-lib: ERROR: cannot shift ledger generations for $file; refusing append" >&2; return 1; }
  fi
  _ledger_without_lock_fds mv "$tmpgz" "${file}.1.gz" || { _ledger_without_lock_fds rm -f "$tmpgz" ${dropped_tmp:+"$dropped_tmp"}; echo "ledger-lib: ERROR: cannot install rotated ledger $file; refusing append" >&2; return 1; }
  printf '%s\n' "$header" >"$file" || { _ledger_without_lock_fds rm -f ${dropped_tmp:+"$dropped_tmp"}; echo "ledger-lib: ERROR: cannot start fresh ledger $file after rotation; refusing append" >&2; return 1; }
  # Prune index rows that existed only in the dropped oldest generation
  # (best-effort; the index never gates evidence writes).
  if [ -n "$dropped_tmp" ]; then
    _ledger_index_prune_dropped "$file" "$dropped_tmp" || true
    _ledger_without_lock_fds rm -f "$dropped_tmp"
  fi
  return 0
}

LEDGER_LOCK_FD=""
ledger_lock_acquire() { # <logfile>: flock <dir>/dispatch-log.lock (bash fd); nonzero on failure. Non-bash shells proceed unlocked.
  local lockfile
  case "${BASH_VERSION:-}" in '') return 0 ;; esac
  lockfile="$( ledger_close_lock_fds; dirname "$1")/dispatch-log.lock"
  command -v flock >/dev/null 2>&1 || { echo "ledger-lib: ERROR: missing flock (util-linux); cannot lock ledger $1" >&2; return 1; }
  exec {LEDGER_LOCK_FD}>"$lockfile" || return 1
  if ! ( ledger_close_other_lock_fds; flock "$LEDGER_LOCK_FD" ); then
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

# ledger_append_locked <file> <header> <field>...: append ONE tab-joined
# row under the per-directory ledger flock (ledger_lock_acquire), creating
# the parent dir (0700, the state-dir pattern) and the header on first use
# under the same lock, so parallel writers across repos can never interleave
# rows or duplicate the header on a fresh file. Nonzero on any failure
# (mkdir/lock/header/append); the lock is always released. Callers must not
# already hold the ledger lock.
ledger_append_locked() {
  local _file="$1" _header="$2" _dir _row="" _f _rc=0
  shift 2
  for _f in "$@"; do _row="${_row:+$_row$'\t'}$_f"; done
  _dir="$( ledger_close_lock_fds; dirname "$_file" )" || return 1
  mkdir -p "$_dir" 2>/dev/null || return 1
  chmod 700 "$_dir" 2>/dev/null || true
  ledger_lock_acquire "$_file" || return 1
  if [ ! -f "$_file" ]; then
    printf '%s\n' "$_header" >"$_file" 2>/dev/null || _rc=1
  fi
  if [ "$_rc" -eq 0 ]; then
    printf '%s\n' "$_row" >>"$_file" 2>/dev/null || _rc=1
  fi
  ledger_lock_release
  return "$_rc"
}

ledger_index_db_for() { # <logfile>: <dir>/ledger-index.sqlite3
  printf '%s/ledger-index.sqlite3\n' "$( ledger_close_lock_fds; dirname "$1")"
}

_ledger_sql_escape() { # <value>: single-quote doubled for SQL literals
  ( ledger_close_lock_fds; printf '%s' "$1" | sed "s/'/''/g" )
}

_ledger_index_prune_dropped() { # <log> <dropped-rows-file>: delete index tuples dropped & not retained; best-effort WARN-only, always returns 0
  command -v sqlite3 >/dev/null 2>&1 || return 0
  local db retained delsql
  db="$( ledger_close_lock_fds; ledger_index_db_for "$1")"
  [ -f "$db" ] || return 0
  retained="$( ledger_close_lock_fds; mktemp)" || return 0
  delsql="$( ledger_close_lock_fds; mktemp)" || { _ledger_without_lock_fds rm -f "$retained"; return 0; }
  if ! ledger_rows "$1" >"$retained" 2>/dev/null; then
    _ledger_without_lock_fds rm -f "$retained" "$delsql"; return 0
  fi
  if ! ( ledger_close_lock_fds; awk -F'\t' '
    function esc(s) { gsub(sprintf("%c", 39), sprintf("%c%c", 39, 39), s); return s }
    FILENAME == ARGV[1] {
      if ($1 == "ts_epoch") next
      seen[$1 SUBSEP $3 SUBSEP $7] = 1
      next
    }
    $1 == "ts_epoch" { next }
    {
      key = $1 SUBSEP $3 SUBSEP $7
      if (key in seen || key in emitted) next
      emitted[key] = 1
      q = sprintf("%c", 39)
      printf "DELETE FROM dispatch_rows WHERE ticket=%s%s%s AND lane=%s%s%s AND ts_epoch=%d;\n", q, esc($7), q, q, esc($3), q, $1 + 0
    }
  ' "$retained" "$2" ) >"$delsql"; then
    echo "ledger-lib: WARN: ticket index prune failed (db=$db); ledger append unaffected" >&2
    _ledger_without_lock_fds rm -f "$retained" "$delsql"; return 0
  fi
  if [ -s "$delsql" ]; then
    # SQL passed as one argv (same contract as the upsert); an oversized
    # prune exceeding argv limits fails here and only warns.
    local _delsql_text
    _delsql_text="$( ledger_close_lock_fds; cat "$delsql")"
    if ! _ledger_without_lock_fds sqlite3 "$db" "$_delsql_text" >/dev/null 2>&1; then
      echo "ledger-lib: WARN: ticket index prune failed (db=$db); ledger append unaffected" >&2
    fi
  fi
  _ledger_without_lock_fds rm -f "$retained" "$delsql"
  return 0
}

ledger_index_upsert() { # <log> <ticket> <lane> <ts_epoch> <source>: best-effort; silent no-op without sqlite3, WARN-only on failure
  command -v sqlite3 >/dev/null 2>&1 || return 0
  local db sql ts_esc ticket_esc lane_esc source_esc
  db="$( ledger_close_lock_fds; ledger_index_db_for "$1")"
  case "${4:-}" in ''|*[!0-9]*) ts_esc=0 ;; *) ts_esc="$4" ;; esac
  while case "$ts_esc" in 0?*) true ;; *) false ;; esac; do ts_esc="${ts_esc#0}"; done
  [ -n "$ts_esc" ] || ts_esc=0
  ticket_esc="$( ledger_close_lock_fds; _ledger_sql_escape "${2:-}")"
  lane_esc="$( ledger_close_lock_fds; _ledger_sql_escape "${3:-}")"
  source_esc="$( ledger_close_lock_fds; _ledger_sql_escape "${5:-}")"
  sql="CREATE TABLE IF NOT EXISTS dispatch_rows(ticket TEXT, lane TEXT, ts_epoch INTEGER, source TEXT, UNIQUE(ticket, lane, ts_epoch, source)); CREATE INDEX IF NOT EXISTS idx_dispatch_rows_ticket ON dispatch_rows(ticket); DELETE FROM dispatch_rows WHERE rowid NOT IN (SELECT MIN(rowid) FROM dispatch_rows GROUP BY ticket, lane, ts_epoch, source); CREATE UNIQUE INDEX IF NOT EXISTS idx_dispatch_rows_ticket_lane_ts_source_uniq ON dispatch_rows(ticket, lane, ts_epoch, source); INSERT OR IGNORE INTO dispatch_rows(ticket, lane, ts_epoch, source) VALUES('${ticket_esc}', '${lane_esc}', ${ts_esc}, '${source_esc}');"
  if ! _ledger_without_lock_fds sqlite3 "$db" "$sql" >/dev/null 2>&1; then
    echo "ledger-lib: WARN: ticket index update failed (db=$db ticket=${2:-}); ledger append unaffected" >&2
  fi
  return 0
}

_ledger_index_query() { # <log> <where>: 0 hit, 1 miss, 2 unavailable (no sqlite3/db/query error)
  command -v sqlite3 >/dev/null 2>&1 || return 2
  local db out
  db="$( ledger_close_lock_fds; ledger_index_db_for "$1")"
  [ -f "$db" ] || return 2
  out="$( ledger_close_lock_fds; sqlite3 "$db" "SELECT 1 FROM dispatch_rows WHERE $2 LIMIT 1;" 2>/dev/null)" || return 2
  [ -n "$out" ]
}

ledger_index_has_ticket() { # <log> <ticket>
  _ledger_index_query "$1" "ticket='$( ledger_close_lock_fds; _ledger_sql_escape "${2:-}")'"
}

ledger_index_has_review() { # <log> <ticket>
  _ledger_index_query "$1" "ticket='$( ledger_close_lock_fds; _ledger_sql_escape "${2:-}")' AND lane IN ('review', 'review-fallback')"
}

ledger_index_has_role_lane() { # <log> <ticket> <role>
  local cond=""
  case "${3:-}" in
    build) cond="lane IN ('build', 'build-fallback')" ;;
    designer) cond="(lane = 'designer' OR lane LIKE 'designer-%')" ;;
    tester) cond="(lane = 'tester' OR lane LIKE 'tester-%')" ;;
    *) return 1 ;;
  esac
  _ledger_index_query "$1" "ticket='$( ledger_close_lock_fds; _ledger_sql_escape "${2:-}")' AND ${cond}"
}

ledger_rows() { # <file>: header+rows across .3.gz/.2.gz/.1.gz/current in order, single header; nonzero when nothing readable
  local file="$1" tmp raw="" n rc=0
  tmp="$( ledger_close_lock_fds; mktemp)" || return 1
  for n in 3 2 1; do
    if [ -f "${file}.${n}.gz" ]; then
      raw=1
      _ledger_without_lock_fds gzip -dc "${file}.${n}.gz" >>"$tmp" 2>/dev/null || rc=1
    fi
  done
  if [ -f "$file" ]; then
    raw=1
    _ledger_without_lock_fds cat "$file" >>"$tmp" 2>/dev/null || rc=1
  fi
  if [ -z "$raw" ]; then _ledger_without_lock_fds rm -f "$tmp"; return 1; fi
  ( ledger_close_lock_fds; awk 'NR==1 { print; next } $1=="ts_epoch" && $2=="ts_iso" { next } { print }' "$tmp" ) || rc=1
  _ledger_without_lock_fds rm -f "$tmp"
  return "$rc"
}

ledger_has_ticket() { # <log> <ticket>: index hit, else full-scan fallback
  [ -n "${2:-}" ] || return 1
  if ledger_index_has_ticket "$1" "$2"; then return 0; fi
  local tmp rc=0
  tmp="$( ledger_close_lock_fds; mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then _ledger_without_lock_fds rm -f "$tmp"; return 1; fi
  ( ledger_close_lock_fds; awk -F'\t' -v t="$2" 'NR==1 && $1=="ts_epoch" { next } $7==t { found=1 } END { exit !found }' "$tmp" ) || rc=$?
  _ledger_without_lock_fds rm -f "$tmp"
  return "$rc"
}

ledger_has_review() { # <log> <ticket>: review|review-fallback row exists
  [ -n "${2:-}" ] || return 1
  if ledger_index_has_review "$1" "$2"; then return 0; fi
  local tmp rc=0
  tmp="$( ledger_close_lock_fds; mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then _ledger_without_lock_fds rm -f "$tmp"; return 1; fi
  ( ledger_close_lock_fds; awk -F'\t' -v t="$2" 'NR==1 && $1=="ts_epoch" { next } ($3=="review" || $3=="review-fallback") && $7==t { found=1 } END { exit !found }' "$tmp" ) || rc=$?
  _ledger_without_lock_fds rm -f "$tmp"
  return "$rc"
}

ledger_has_role_lane() { # <log> <ticket> <role>: build|designer|tester lane row exists
  case "${3:-}" in build|designer|tester) ;; *) return 1 ;; esac
  [ -n "${2:-}" ] || return 1
  if ledger_index_has_role_lane "$1" "$2" "$3"; then return 0; fi
  local tmp rc=0
  tmp="$( ledger_close_lock_fds; mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then _ledger_without_lock_fds rm -f "$tmp"; return 1; fi
  ( ledger_close_lock_fds; awk -F'\t' -v t="$2" -v r="$3" '
    NR==1 && $1=="ts_epoch" { next }
    $7 != t { next }
    (r=="designer" && $3 ~ /^designer(-|$)/) ||
    (r=="tester" && $3 ~ /^tester(-|$)/) ||
    (r=="build" && ($3=="build" || $3=="build-fallback")) { found=1 }
    END { exit !found }
  ' "$tmp" ) || rc=$?
  _ledger_without_lock_fds rm -f "$tmp"
  return "$rc"
}

ledger_latest_role_lane_ok() { # <log> <ticket> <role>: most recent builder-lane dispatch belongs to <role> (scan-only: order semantics)
  case "${3:-}" in build|designer|tester) ;; *) return 1 ;; esac
  [ -n "${2:-}" ] || return 1
  local tmp rc=0
  tmp="$( ledger_close_lock_fds; mktemp)" || return 1
  if ! ledger_rows "$1" >"$tmp" 2>/dev/null; then _ledger_without_lock_fds rm -f "$tmp"; return 1; fi
  ( ledger_close_lock_fds; awk -F'\t' -v t="$2" -v r="$3" '
    NR==1 && $1=="ts_epoch" { next }
    {
      if ($7 != t) next
      if ($3 ~ /^designer(-|$)/) last="designer"
      else if ($3 ~ /^tester(-|$)/) last="tester"
      else if ($3=="build" || $3=="build-fallback") last="build"
    }
    END { exit !(last==r) }
  ' "$tmp" ) || rc=$?
  _ledger_without_lock_fds rm -f "$tmp"
  return "$rc"
}
