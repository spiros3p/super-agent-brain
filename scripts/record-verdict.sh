#!/usr/bin/env bash
# record-verdict.sh - single writer for audit-confirmed test-bug verdicts.
# Usage: record-verdict.sh --ticket <ticket> --audit-ref <ts_epoch|ts_iso>
#   --path <glob> [--path <glob> ...] --note <text>
#
# Appends one row per path to <state>/verdicts.tsv with columns:
#   ts_epoch | ticket | verdict | audit_ref | path | note
# Refuses unless --audit-ref matches an audits/research dispatch row for the
# same ticket in <state>/dispatch-log.tsv (audit-confirmed evidence).
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=ledger-lib.sh
. "$ROOT/scripts/ledger-lib.sh"
if [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ] && [ -n "${OPENCODE_EXEC_STATE:-}" ]; then
  STATE="$OPENCODE_EXEC_STATE"
else
  STATE="$ROOT/.opencode-exec"
fi
TICKET=""; AUDIT_REF=""; NOTE=""
PATHS_TMP=""
cleanup() { [ -z "${PATHS_TMP:-}" ] || rm -f "$PATHS_TMP"; }
trap cleanup 0

die() { echo "record-verdict: $*" >&2; exit 64; }
no_ctrl() { # <name> <value>: reject tab/CR/LF (TSV integrity)
  case "$2" in
    *"$(printf '\t')"*|*"$(printf '\r')"*|*"
"*) die "$1 must not contain tab, CR, or newline" ;;
  esac
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; TICKET="$2"; shift 2 ;;
    --audit-ref) [ $# -ge 2 ] || die "--audit-ref needs a value"; AUDIT_REF="$2"; shift 2 ;;
    --path) [ $# -ge 2 ] || die "--path needs a value"; _p="$2"; shift 2
      no_ctrl "path" "$_p"
      [ -n "$_p" ] || die "--path must be non-empty"
      case "$_p" in
        '**'|'**/*'|'*'|'**/**') die "--path '$_p' is too broad (bind the verdict to a scoped glob)" ;;
      esac
      _rv_first="${_p%%/*}"
      case "$_rv_first" in
        '*'*|'?'*) die "--path '$_p' is too broad: first character must be literal (bind the verdict to a scoped glob)" ;;
      esac
      case "$_p" in
        */*)
          case "$_rv_first" in
            *'*'*|*'?'*) die "--path '$_p' is too broad: first segment must be a literal directory (bind the verdict to a scoped glob)" ;;
          esac
          ;;
      esac
      if [ -z "$PATHS_TMP" ]; then
        PATHS_TMP="$(mktemp)" || die "cannot create temp file"
      fi
      printf '%s\n' "$_p" >>"$PATHS_TMP" ;;
    --note) [ $# -ge 2 ] || die "--note needs a value"; NOTE="$2"; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) die "unknown arg $1" ;;
  esac
done

[ -n "$TICKET" ] || die "--ticket is required"
[ -n "$AUDIT_REF" ] || die "--audit-ref is required"
[ -n "$NOTE" ] || die "--note is required"
[ -n "$PATHS_TMP" ] && [ -s "$PATHS_TMP" ] || die "at least one --path is required"
no_ctrl "ticket" "$TICKET"
no_ctrl "audit-ref" "$AUDIT_REF"
no_ctrl "note" "$NOTE"

LOG="$STATE/dispatch-log.tsv"
VERDICTS="$STATE/verdicts.tsv"
if [ ! -f "$LOG" ] && [ ! -f "$LOG.1.gz" ] && [ ! -f "$LOG.2.gz" ] && [ ! -f "$LOG.3.gz" ]; then
  die "missing dispatch log at $LOG"
fi
command -v flock >/dev/null 2>&1 || die "missing flock (util-linux): cannot lock verdicts ledger"

# Scan across rotated generations via ledger_rows (ledger-lib.sh, B8):
# current + .1.gz..3.gz, so an audits/research row that rotated out of
# the current file still confirms the audit-ref.
if ! ledger_rows "$LOG" | awk -F'\t' -v t="$TICKET" -v r="$AUDIT_REF" '
  NR==1 && $1=="ts_epoch" { next }
  ($3=="audits" || $3=="audits-fallback" || $3=="research" || $3=="research-fallback") && $7==t && ($1==r || $2==r) { found=1 }
  END { exit !found }
'; then
  die "audit-ref '$AUDIT_REF' does not match an audits/research dispatch row for ticket '$TICKET' in $LOG"
fi

# Redact this ticket's registered secrets from the note (IDEA-047).
# Missing tool/registry leaves the note unchanged (tool absent = redact
# identity per secret-registry contract; missing registry = passthrough,
# exit 0) and never blocks the write.
# Fail-closed (audit-p0 A1, IDEA-063/P1-2): redactor failure — nonzero exit
# OR empty output for the (non-empty, checked above) note, same detection
# as opencode-exec.sh secret_redact_all — dies 64 WITHOUT appending any
# verdict row. An unredacted note must never land in verdicts.tsv.
if [ -x "$ROOT/scripts/secret-registry.sh" ]; then
  _rv_tmp="$(mktemp)" || die "cannot create temp file"
  _rv_rc=0
  printf '%s' "$NOTE" | "$ROOT/scripts/secret-registry.sh" redact --ticket "$TICKET" >"$_rv_tmp" || _rv_rc=$?
  if [ "$_rv_rc" -ne 0 ] || [ ! -s "$_rv_tmp" ]; then
    rm -f "$_rv_tmp"
    die "secret redaction failed for note (ticket $TICKET, helper exit $_rv_rc); refusing to write verdict unredacted"
  fi
  NOTE="$(cat "$_rv_tmp")"
  rm -f "$_rv_tmp"
fi

mkdir -p "$STATE"
exec 9>"$STATE/verdicts.lock" || die "cannot open verdicts lock"
flock 9 || die "cannot lock verdicts ledger"
if [ ! -f "$VERDICTS" ]; then
  printf 'ts_epoch\tticket\tverdict\taudit_ref\tpath\tnote\n' >"$VERDICTS"
fi
TS="$(date +%s)"
while IFS= read -r _p || [ -n "${_p:-}" ]; do
  [ -n "${_p:-}" ] || continue
  printf '%s\t%s\ttest-bug\t%s\t%s\t%s\n' "$TS" "$TICKET" "$AUDIT_REF" "$_p" "$NOTE" >>"$VERDICTS"
done <"$PATHS_TMP"
echo "record-verdict: recorded test-bug verdict for $TICKET (audit $AUDIT_REF)" >&2
