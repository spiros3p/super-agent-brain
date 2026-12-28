#!/usr/bin/env bash
# secret-registry.sh - per-ticket secret registry + literal redaction.
# Usage:
#   secret-registry.sh add --ticket <t>
#     Reads ONE secret value from stdin (strip ONE trailing LF and one
#     preceding CR only). Row appended: ts_epoch<TAB>ticket<TAB>value.
#     Duplicate values for the same ticket are still appended (no dedupe
#     on write; redact dedupes before matching).
#   secret-registry.sh redact [--ticket <t>|--all]
#     stdin -> stdout. No flag = --all; --ticket restricts to that
#     ticket's rows. Missing registry = passthrough unchanged, exit 0.
#     Replacement is the literal "[REDACTED]" + its JSON-escaped form,
#     longest first, awk index()/substr only (never regex/glob on raw value); stage failure = empty stdout + exit 64.
# State dir: ${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec} (same as
# opencode-exec.sh); registry <state>/secrets.tsv, always mode 0600,
# flock-guarded append (secrets.lock sibling, like record-verdict.sh).
# NEVER prints secret values: stdout/stderr/errors carry counts/names only.
# KNOWN GAPS (by design, out of scope):
# - Session storage at rest: opencode-exec.sh post-run sweep redacts text
#   transcripts/logs under the per-ticket state dir (*.txt *.md *.jsonl
#   *.log, --all, temp+mv) and the ticket dir is 0700; remaining gap =
#   sqlite/open session DB files (.db etc.) excluded from the sweep —
#   protected by 0700 dir + gitignored state ONLY, not content-redacted.
# - The registry itself is plaintext at rest (0600, gitignored state dir);
#   anyone who can read it owns the secrets.
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
REG="$STATE/secrets.tsv"
LOCK="$STATE/secrets.lock"

TMP_A=""; TMP_B=""; TMP_C=""; TMP_D=""; TMP_E=""
cleanup() {
  [ -z "${TMP_A:-}" ] || rm -f "$TMP_A"
  [ -z "${TMP_B:-}" ] || rm -f "$TMP_B"
  [ -z "${TMP_C:-}" ] || rm -f "$TMP_C"
  [ -z "${TMP_D:-}" ] || rm -f "$TMP_D"
  [ -z "${TMP_E:-}" ] || rm -f "$TMP_E"
}
trap cleanup 0

die() { echo "secret-registry: $*" >&2; exit 64; }
no_ctrl() { # <name> <value>: reject tab/CR/LF (TSV integrity)
  case "$2" in
    *"$(printf '\t')"*|*"$(printf '\r')"*|*"
"*) die "$1 must not contain tab, CR, or newline" ;;
  esac
}
last_hex() { tail -c 1 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n'; }
trim_last_byte() { # <file>: drop exactly its last byte
  _n="$(wc -c <"$1")"; _n=$((_n - 1))
  if [ "$_n" -le 0 ]; then : >"$1"; else head -c "$_n" "$1" >"$1.trim" && mv "$1.trim" "$1"; fi
}

cmd_add() {
  TICKET=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; TICKET="$2"; shift 2 ;;
      -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
      *) die "unknown arg $1" ;;
    esac
  done
  [ -n "$TICKET" ] || die "--ticket is required"
  no_ctrl "ticket" "$TICKET"

  TMP_A="$(mktemp)" || die "cannot create temp file"
  cat >"$TMP_A"
  # Strip ONE trailing LF, then one preceding CR (CRLF line ending).
  if [ -s "$TMP_A" ] && [ "$(last_hex "$TMP_A")" = "0a" ]; then trim_last_byte "$TMP_A"; fi
  if [ -s "$TMP_A" ] && [ "$(last_hex "$TMP_A")" = "0d" ]; then trim_last_byte "$TMP_A"; fi
  # Sentinel suffix so $(...) cannot strip meaningful trailing newlines:
  # a value still ending in LF/CR after the one-strip above must die below.
  VALUE="$(cat "$TMP_A"; printf 'x')"; VALUE="${VALUE%x}"
  rm -f "$TMP_A"; TMP_A=""
  [ -n "$VALUE" ] || die "secret value must be non-empty"
  [ "${#VALUE}" -ge 8 ] || die "secret value must be at least 8 characters"
  no_ctrl "secret value" "$VALUE"

  command -v flock >/dev/null 2>&1 || die "missing flock (util-linux): cannot lock secret registry"
  mkdir -p "$STATE" || die "cannot create state dir $STATE"
  exec 9>"$LOCK" || die "cannot open secrets lock"
  flock 9 || die "cannot lock secret registry"
  # Tighten BEFORE any append (umask 077 covers only new files): a
  # pre-existing loose-mode registry is 0600 before a secret lands in it.
  touch "$REG" || die "cannot create secret registry"
  chmod 0600 "$REG" || die "cannot chmod secret registry"
  printf '%s\t%s\t%s\n' "$(date +%s)" "$TICKET" "$VALUE" >>"$REG" || die "cannot append to secret registry"
  chmod 0600 "$REG" || die "cannot chmod secret registry"
  _count="$(awk 'END{print NR+0}' "$REG")"
  echo "secret-registry: added secret for ticket $TICKET (registry rows: $_count)" >&2
}

cmd_redact() {
  FILTER=""; ALL=0; SAW_TICKET=0; SAW_ALL=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; FILTER="$2"; SAW_TICKET=1; shift 2 ;;
      --all) ALL=1; SAW_ALL=1; shift ;;
      -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
      *) die "unknown arg $1" ;;
    esac
  done
  if [ "$SAW_TICKET" = "1" ] && [ "$SAW_ALL" = "1" ]; then die "use only one of --ticket or --all"; fi
  if [ "$SAW_TICKET" = "0" ] && [ "$SAW_ALL" = "0" ]; then ALL=1; fi
  # Missing registry = passthrough, detected explicitly BEFORE the
  # pipeline: empty stage output must never be read as "no rows".
  [ -f "$REG" ] || { cat; exit 0; }

  # Deduped matching values, longest first (overlap-safe). sh has no
  # pipefail, so run awk|sort|cut as sequential stages to temp files,
  # checking each rc: any stage failure dies 64 with nothing written to
  # stdout (fail closed; error carries no values).
  TMP_A="$(mktemp)" || die "cannot create temp file"
  TMP_B="$(mktemp)" || die "cannot create temp file"
  TMP_D="$(mktemp)" || die "cannot create temp file"
  TMP_E="$(mktemp)" || die "cannot create temp file"
  awk -F'\t' -v t="$FILTER" -v all="$ALL" '
    function json_escape(s,   out, i, c, k, code) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else if (c == "\n") out = out "\\n"
        else if (c == "\r") out = out "\\r"
        else if (c == "\t") out = out "\\t"
        else if (c < " ") {
          code = 0
          for (k = 1; k < 32; k++) if (sprintf("%c", k) == c) { code = k; break }
          out = out sprintf("\\u%04x", code)
        } else out = out c
      }
      return out
    }
    function emit(v) {
      if (!(v in seen)) { seen[v] = 1; print length(v) "\t" v }
    }
    NF >= 3 && (all == "1" || $2 == t) {
      v = $3
      emit(v)
      e = json_escape(v)
      if (e != v) emit(e)
    }' "$REG" >"$TMP_D" || die "redact failed: registry scan stage"
  sort -t "$(printf '\t')" -k1,1nr "$TMP_D" >"$TMP_E" || die "redact failed: sort stage"
  cut -f2- "$TMP_E" >"$TMP_A" || die "redact failed: cut stage"
  if [ ! -s "$TMP_A" ]; then cat; exit 0; fi

  TMP_C="$(mktemp)" || die "cannot create temp file"
  cat >"$TMP_C" || die "redact failed: cannot read input"
  HAVE_NL=1
  if [ -s "$TMP_C" ] && [ "$(last_hex "$TMP_C")" != "0a" ]; then HAVE_NL=0; fi
  awk -v sf="$TMP_A" '
    BEGIN {
      n = 0
      while ((getline s < sf) > 0) { if (s != "") { n++; sec[n] = s } }
      close(sf)
    }
    {
      line = $0
      for (i = 1; i <= n; i++) {
        s = sec[i]; out = ""
        while ((p = index(line, s)) > 0) {
          out = out substr(line, 1, p - 1) "[REDACTED]"
          line = substr(line, p + length(s))
        }
        line = out line
      }
      print line
    }' "$TMP_C" >"$TMP_B" || die "redact failed: substitution stage"
  # awk always terminates each printed line; drop the added byte when the
  # input had no final newline so its presence/absence is preserved.
  if [ "$HAVE_NL" = "0" ] && [ -s "$TMP_B" ]; then trim_last_byte "$TMP_B" || die "redact failed: trim stage"; fi
  cat "$TMP_B" || die "redact failed: cannot write output"
}

[ "$#" -ge 1 ] || die "subcommand is required (add|redact)"
SUB="$1"; shift
case "$SUB" in
  add) cmd_add "$@" ;;
  redact) cmd_redact "$@" ;;
  -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
  *) die "unknown subcommand $SUB (want add|redact)" ;;
esac
