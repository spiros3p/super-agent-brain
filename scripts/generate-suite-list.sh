#!/usr/bin/env bash
# Generate offline suite list for scripts/README.md from the SAME discovery
# run-tests.sh uses: explicit scripts/check-model-routing.sh first, then
# sorted unique scripts/*.test.sh scripts/test-*.sh scripts/tests/test-*.sh.
# Purpose = first sentence of the joined first 3 contiguous header comment
# lines of the suite file (after shebang, stop at blank/non-comment, lines
# joined with single spaces, leading # stripped); cut at the first
# sentence-ending period ('.' followed by space/end) if present, else hard
# cut at a word boundary within 120 chars (no ellipsis). Fallback basename.
# Purpose sanitized for markdown table + repo-wide ADR guard:
# pipes escaped, banned stale-ADR literal replaced with ADR-0xx (generated
# section lives in scanned scripts/README.md; importing the banned literal
# verbatim from check-adr-refs.test.sh header would re-trip that guard).
# Stdout mode prints section; --write replaces between
# <!-- BEGIN GENERATED SUITES --> and <!-- END GENERATED SUITES --> markers.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
TARGET="$ROOT/scripts/README.md"

MODE="stdout"
case "${1:-}" in
  "") MODE="stdout" ;;
  --write)
    [ "$#" -eq 1 ] || { echo "generate-suite-list: --write takes no extra args" >&2; exit 2; }
    MODE="write"
    ;;
  *)
    echo "generate-suite-list: unknown arg: $1 (usage: generate-suite-list.sh [--write])" >&2
    exit 2
    ;;
esac

cd "$ROOT" || exit 1

discovered=()
for pat in scripts/*.test.sh scripts/test-*.sh scripts/tests/test-*.sh; do
  [ -e "$pat" ] || continue
  discovered+=("$pat")
done
if [ "${#discovered[@]}" -eq 0 ]; then
  echo "generate-suite-list: no test suites discovered (scripts/*.test.sh scripts/test-*.sh scripts/tests/test-*.sh); refusing to emit empty list" >&2
  exit 2
fi
suites=(scripts/check-model-routing.sh)
while IFS= read -r suite; do
  suites+=("$suite")
done < <(printf '%s\n' "${discovered[@]}" | sort -u)

purpose_of() {
  local f="$1" line text joined="" count=0 seen_comment=0
  # Up to 3 contiguous header comment lines after the shebang; stop at the
  # first blank/non-comment line. Empty '#' lines are skipped uncounted.
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '#!'*)
        if [ "$seen_comment" -eq 0 ] && [ "$count" -eq 0 ]; then continue; fi
        break ;;
      '#'*)
        seen_comment=1
        text="${line#\#}"
        text="${text# }"
        # trim trailing whitespace
        text="$(printf '%s' "$text" | sed 's/[[:space:]]*$//')"
        [ -n "$text" ] || continue
        if [ -n "$joined" ]; then joined="$joined $text"; else joined="$text"; fi
        count=$((count + 1))
        [ "$count" -lt 3 ] || break
        ;;
      *) break ;;
    esac
  done < "$f"
  if [ -z "$joined" ]; then
    basename "$f"
    return 0
  fi
  # Cut at the first sentence-ending period ('.' at end or before space);
  # periods inside words (filenames, versions) do not end a sentence.
  local i c cut=""
  for ((i = 0; i < ${#joined}; i++)); do
    c="${joined:i:1}"
    [ "$c" = "." ] || continue
    if [ $((i + 1)) -ge ${#joined} ] || [ "${joined:i+1:1}" = " " ]; then
      cut="${joined:0:i+1}"
      break
    fi
  done
  if [ -n "$cut" ]; then
    printf '%s' "$cut"
    return 0
  fi
  # No sentence period: hard cut within 120 chars at a word boundary.
  if [ "${#joined}" -gt 120 ]; then
    local head120 last_space
    head120="${joined:0:120}"
    last_space="${head120% *}"
    if [ "$last_space" != "$head120" ]; then
      printf '%s' "$last_space"
    else
      printf '%s' "$head120"
    fi
    return 0
  fi
  printf '%s' "$joined"
}

generate() {
  printf '| Suite | Purpose |\n'
  printf '|---|---|\n'
  local s p
  for s in "${suites[@]}"; do
    if [ ! -f "$s" ]; then
      echo "generate-suite-list: discovered suite missing on disk: $s" >&2
      return 2
    fi
    p="$(purpose_of "$s")"
    # Escape pipes so purpose cannot break the markdown table.
    p="${p//|/\\|}"
    # Banned literal must not be re-imported into scanned markdown (see header).
    # Token built by concatenation so this file itself carries no banned literal.
    local banned="ADR-0""18"
    p="${p//$banned/ADR-0xx}"
    printf "| \`%s\` | %s |\n" "$s" "$p"
  done
}

TMP_OUT="$(mktemp)"
trap 'rm -f "$TMP_OUT"' EXIT
generate > "$TMP_OUT"

if [ "$MODE" = "stdout" ]; then
  cat "$TMP_OUT"
  exit 0
fi

[ -f "$TARGET" ] || { echo "generate-suite-list: target not found: $TARGET" >&2; exit 2; }
BEGIN='<!-- BEGIN GENERATED SUITES -->'
END='<!-- END GENERATED SUITES -->'
n_begin="$(grep -cxF -- "$BEGIN" "$TARGET" || true)"
n_end="$(grep -cxF -- "$END" "$TARGET" || true)"
if [ "$n_begin" != "1" ] || [ "$n_end" != "1" ]; then
  echo "generate-suite-list: $TARGET must contain exactly one BEGIN and one END GENERATED SUITES marker (begin=$n_begin end=$n_end)" >&2
  exit 2
fi
TMP_NEW="$(mktemp)"
trap 'rm -f "$TMP_OUT" "$TMP_NEW"' EXIT
awk -v begin="$BEGIN" -v endm="$END" -v genfile="$TMP_OUT" '
  BEGIN { in_section = 0; inserted = 0 }
  $0 == begin {
    print
    while ((getline line < genfile) > 0) print line
    close(genfile)
    inserted = 1
    in_section = 1
    next
  }
  in_section && $0 == endm { in_section = 0; print; next }
  in_section { next }
  { print }
  END { if (!inserted || in_section) exit 2 }
' "$TARGET" > "$TMP_NEW" || { echo "generate-suite-list: marker order invalid in $TARGET" >&2; exit 2; }
cat "$TMP_NEW" > "$TARGET"
echo "generate-suite-list: wrote ${#suites[@]} suites to $TARGET"
