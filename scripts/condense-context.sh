#!/usr/bin/env bash
# Condense oversized dispatch context to a character budget. Opt-in helper
# only: wired into nothing (no guard/exec/pump changes); callers invoke it
# explicitly and feed stdout to the next dispatch (e.g. context.md).
# Usage: condense-context.sh [--budget N] [--summary FILE] <input-file>
#   Budget is in chars (bytes), default 8000; --budget overrides, else
#   $CONDENSE_BUDGET, else 8000. Non-positive/non-numeric budget exits 2.
# Stage 0 passthrough: input <= budget -> byte-identical output, no footer.
# Stage 1 elision (no --summary): head + one-line marker
#   "[condensed: elided <n> chars]" + tail, split roughly half the usable
#   budget; n is the exact count of input chars not emitted. One separator
#   byte is reserved before the marker and before the footer whether or not
#   the neighbouring chunk already ends in a newline, so total output
#   (marker + separators + footer included) never exceeds budget.
# Summary mode (--summary FILE, input > budget): the summary file's content
#   replaces elision. If the summary itself exceeds the usable budget, the
#   same elision is applied to the summary content (marker counts summary
#   chars elided).
# Footer (only when condensed, counts inside budget):
#   "raw: <input-path-as-given>", plus "digest: IDEAS/INDEX.md" when the
#   input path matches */IDEAS/raw/* (or starts IDEAS/raw/).
# Tiny budgets: content shrinks first, never exceeding budget. If
#   marker+footer alone exceed budget, head/tail are empty and the
#   marker+footer text is truncated to exactly budget chars (exit 0).
# Exit: 0 ok, 2 usage/io error (unknown flag, missing/unreadable input or
#   summary, bad budget).
set -euo pipefail

BUDGET="${CONDENSE_BUDGET:-8000}"
SUMMARY=""
INPUT=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --budget)
      [ "$#" -ge 2 ] || { echo "condense-context: --budget needs a value" >&2; exit 2; }
      BUDGET="$2"; shift 2 ;;
    --budget=*) BUDGET="${1#--budget=}"; shift ;;
    --summary)
      [ "$#" -ge 2 ] || { echo "condense-context: --summary needs a value" >&2; exit 2; }
      SUMMARY="$2"; shift 2 ;;
    --summary=*) SUMMARY="${1#--summary=}"; shift ;;
    -h|--help)
      echo "usage: condense-context.sh [--budget N] [--summary FILE] <input-file>"; exit 0 ;;
    --) shift; break ;;
    --*) echo "condense-context: unknown flag: $1" >&2; exit 2 ;;
    *)
      if [ -z "$INPUT" ]; then INPUT="$1";
      else echo "condense-context: unexpected argument: $1" >&2; exit 2; fi
      shift ;;
  esac
done
for arg in "$@"; do
  if [ -z "$INPUT" ]; then INPUT="$arg";
  else echo "condense-context: unexpected argument: $arg" >&2; exit 2; fi
done

[ -n "$INPUT" ] || { echo "condense-context: missing input file" >&2; exit 2; }
case "$BUDGET" in
  ''|*[!0-9]*) echo "condense-context: --budget must be a positive integer: $BUDGET" >&2; exit 2 ;;
esac
# Strip leading zeros so arithmetic does not treat e.g. 08 as octal.
BUDGET=$((10#$BUDGET))
[ "$BUDGET" -gt 0 ] || { echo "condense-context: --budget must be positive: $BUDGET" >&2; exit 2; }
[ -f "$INPUT" ] && [ -r "$INPUT" ] || { echo "condense-context: cannot read input: $INPUT" >&2; exit 2; }
if [ -n "$SUMMARY" ]; then
  [ -f "$SUMMARY" ] && [ -r "$SUMMARY" ] || { echo "condense-context: cannot read summary: $SUMMARY" >&2; exit 2; }
fi

byte_len() { # <file> -> byte count
  local n
  n=$(wc -c <"$1")
  printf '%s' "${n//[[:space:]]/}"
}

ends_newline() { # <file> [count]: true if last byte of file (or first <count> bytes) is \n
  local f="$1" count="${2:-}"
  if [ -n "$count" ]; then
    [ "$count" -gt 0 ] || return 1
    [ "$(head -c "$count" "$f" | tail -c 1 | wc -l | tr -d ' ')" = "1" ]
  else
    [ "$(tail -c 1 "$f" | wc -l | tr -d ' ')" = "1" ]
  fi
}

FOOTER="raw: $INPUT"$'\n'
case "$INPUT" in
  IDEAS/raw/*|*/IDEAS/raw/*) FOOTER="${FOOTER}digest: IDEAS/INDEX.md"$'\n' ;;
esac
FOOTER_LEN=$(printf '%s' "$FOOTER" | wc -c | tr -d ' ')

# emit_elided <file> <len>: head + marker + tail + footer, <= budget.
emit_elided() {
  local src="$1" src_len="$2"
  local marker marker_len overhead content_len elided head_len tail_len _iter next_elided
  content_len=$BUDGET
  marker=""
  # Marker length depends on elided's digit count, which depends on the
  # content allowance the marker leaves; iterate to a fixed point.
  for _iter in 1 2 3 4 5 6 7 8 9 10; do
    elided=$((src_len - content_len))
    [ "$elided" -ge 0 ] || elided=0
    marker="[condensed: elided $elided chars]"
    marker_len=$(( ${#marker} + 1 )) # + trailing newline
    overhead=$((FOOTER_LEN + marker_len + 2)) # reserved separators
    if [ "$overhead" -ge "$BUDGET" ]; then
      content_len=0
    else
      content_len=$((BUDGET - overhead))
    fi
    next_elided=$((src_len - content_len))
    [ "$next_elided" -ge 0 ] || next_elided=0
    [ "$next_elided" = "$elided" ] && break
  done
  # Final marker must match final content_len exactly.
  elided=$((src_len - content_len))
  [ "$elided" -ge 0 ] || elided=0
  marker="[condensed: elided $elided chars]"
  marker_len=$(( ${#marker} + 1 ))

  if [ $((marker_len + FOOTER_LEN)) -gt "$BUDGET" ]; then
    # Tiny budget: marker+footer alone do not fit; emit them truncated.
    printf '%s\n%s' "$marker" "$FOOTER" | head -c "$BUDGET"
    return 0
  fi
  if [ "$content_len" -gt "$src_len" ]; then
    content_len=$src_len
    elided=0
    marker="[condensed: elided $elided chars]"
  fi
  head_len=$((content_len / 2))
  tail_len=$((content_len - head_len))
  if [ "$head_len" -gt 0 ]; then
    head -c "$head_len" "$src"
    ends_newline "$src" "$head_len" || printf '\n'
  fi
  printf '%s\n' "$marker"
  if [ "$tail_len" -gt 0 ]; then
    tail -c "$tail_len" "$src"
    ends_newline "$src" || printf '\n'
  fi
  printf '%s' "$FOOTER"
}

INPUT_LEN=$(byte_len "$INPUT")

# Stage 0: passthrough, byte-identical, no footer.
if [ "$INPUT_LEN" -le "$BUDGET" ]; then
  cat "$INPUT"
  exit 0
fi

if [ -n "$SUMMARY" ]; then
  SUMMARY_LEN=$(byte_len "$SUMMARY")
  # Reserve one separator byte before the footer.
  if [ $((SUMMARY_LEN + FOOTER_LEN + 1)) -le "$BUDGET" ]; then
    cat "$SUMMARY"
    if [ "$SUMMARY_LEN" -gt 0 ] && ! ends_newline "$SUMMARY"; then
      printf '\n'
    fi
    printf '%s' "$FOOTER"
  else
    emit_elided "$SUMMARY" "$SUMMARY_LEN"
  fi
  exit 0
fi

emit_elided "$INPUT" "$INPUT_LEN"
exit 0
