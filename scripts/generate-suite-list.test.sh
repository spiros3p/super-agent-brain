#!/usr/bin/env bash
# Offline tests for scripts/generate-suite-list.sh. Pins generator output ==
# committed section in scripts/README.md (drift guard), --write round-trip in
# a temp root, unknown-arg fail-loud, empty-discovery fail-loud. No network.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
GEN="$HERE/generate-suite-list.sh"
README="$ROOT/scripts/README.md"

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
not_ok() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

extract_section() {
  awk '/^<!-- BEGIN GENERATED SUITES -->$/{f=1;next} /^<!-- END GENERATED SUITES -->$/{f=0} f' "$1"
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

# 1. Generator output == committed section in scripts/README.md.
if bash "$GEN" > "$TMP/gen.out" 2> "$TMP/gen.err" && extract_section "$README" > "$TMP/committed.out" && diff -u "$TMP/committed.out" "$TMP/gen.out" > "$TMP/diff.out" 2>&1 && [ -s "$TMP/gen.out" ]; then
  ok "committed-section-matches-generator"
else
  not_ok "committed-section-matches-generator"
  cat "$TMP/gen.err" "$TMP/diff.out" 2>/dev/null || true
fi

# 2. Output is a table, checker first, every discovered suite present once.
if head -n 2 "$TMP/gen.out" | grep -qF '| Suite | Purpose |' \
  && grep -qF "\`scripts/check-model-routing.sh\`" "$TMP/gen.out" \
  && [ "$(grep -c . "$TMP/gen.out")" -ge 3 ]; then
  # row count: header + separator + checker + discovered glob suites
  discovered_n="$(cd "$ROOT" && printf '%s\n' scripts/*.test.sh scripts/test-*.sh scripts/tests/test-*.sh | sort -u | wc -l)"
  rows_n="$(( $(grep -c "^| \`" "$TMP/gen.out") - 1 ))"
  if [ "$rows_n" -eq "$discovered_n" ]; then
    ok "discovery-parity-with-run-tests-globs"
  else
    not_ok "discovery-parity-with-run-tests-globs (rows=$rows_n discovered=$discovered_n)"
  fi
else
  not_ok "discovery-parity-with-run-tests-globs (bad header)"
fi

# 3. Unknown arg fails loud.
rc=0; out="$(bash "$GEN" --bogus 2>&1)" || rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -qF 'unknown arg'; then
  ok "unknown-arg-fails-loud"
else
  not_ok "unknown-arg-fails-loud (rc=$rc): $out"
fi

# 4. Empty discovery fails loud (temp root, generator copied there).
mkdir -p "$TMP/empty/scripts"
cp "$GEN" "$TMP/empty/scripts/generate-suite-list.sh"
rc=0; out="$(bash "$TMP/empty/scripts/generate-suite-list.sh" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -qF 'no test suites discovered'; then
  ok "empty-discovery-fails-loud"
else
  not_ok "empty-discovery-fails-loud (rc=$rc): $out"
fi

# 5. --write round-trip in temp root: stale section replaced, idempotent.
mkdir -p "$TMP/root/scripts/tests"
cp "$GEN" "$TMP/root/scripts/generate-suite-list.sh"
printf '#!/usr/bin/env bash\n# Temp purpose line\n' > "$TMP/root/scripts/alpha.test.sh"
printf '#!/usr/bin/env bash\n' > "$TMP/root/scripts/check-model-routing.sh"
printf '# scripts/\n\n<!-- BEGIN GENERATED SUITES -->\n| stale | row |\n<!-- END GENERATED SUITES -->\n\ntail\n' > "$TMP/root/scripts/README.md"
if bash "$TMP/root/scripts/generate-suite-list.sh" --write > "$TMP/write.out" 2>&1 \
  && extract_section "$TMP/root/scripts/README.md" > "$TMP/written.out" \
  && bash "$TMP/root/scripts/generate-suite-list.sh" > "$TMP/regen.out" \
  && diff -q "$TMP/written.out" "$TMP/regen.out" >/dev/null \
  && grep -qF 'Temp purpose line' "$TMP/written.out" \
  && ! grep -qF 'stale' "$TMP/root/scripts/README.md"; then
  ok "write-mode-round-trip"
else
  not_ok "write-mode-round-trip"
  cat "$TMP/write.out" "$TMP/root/scripts/README.md" 2>/dev/null || true
fi

# 6. --write with missing markers fails loud.
printf '# no markers\n' > "$TMP/root/scripts/README.md"
rc=0; out="$(bash "$TMP/root/scripts/generate-suite-list.sh" --write 2>&1)" || rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -qF 'GENERATED SUITES marker'; then
  ok "write-missing-markers-fails-loud"
else
  not_ok "write-missing-markers-fails-loud (rc=$rc): $out"
fi

# 7. Purpose extraction (productize review fix6): up to 3 contiguous header
#    comment lines joined with single spaces, cut at first sentence period;
#    no period -> word-boundary cut within 120 chars.
mkdir -p "$TMP/joinroot/scripts"
cp "$GEN" "$TMP/joinroot/scripts/generate-suite-list.sh"
printf '#!/usr/bin/env bash\n' > "$TMP/joinroot/scripts/check-model-routing.sh"
{
  printf '#!/usr/bin/env bash\n'
  printf '# Wrapped purpose starts here and\n'
  printf '# continues onto line two. Second sentence dropped.\n'
  printf '# Third line dropped too.\n'
} > "$TMP/joinroot/scripts/alpha.test.sh"
{
  printf '#!/usr/bin/env bash\n'
  printf '# Alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu extra words here to pass one hundred twenty characters surely\n'
} > "$TMP/joinroot/scripts/beta.test.sh"
if bash "$TMP/joinroot/scripts/generate-suite-list.sh" > "$TMP/join.out" 2> "$TMP/join.err" \
  && grep -qF 'Wrapped purpose starts here and continues onto line two.' "$TMP/join.out" \
  && ! grep -qF 'Second sentence dropped.' "$TMP/join.out" \
  && ! grep -qF 'Third line dropped' "$TMP/join.out"; then
  ok "purpose-joins-wrapped-header-first-sentence"
else
  not_ok "purpose-joins-wrapped-header-first-sentence"
  cat "$TMP/join.err" "$TMP/join.out" 2>/dev/null || true
fi
beta_len="$(grep 'beta.test.sh' "$TMP/join.out" | awk '{ print length }')"
if [ -n "$beta_len" ] && [ "$beta_len" -le 165 ] \
  && grep -qF 'Alpha bravo charlie' "$TMP/join.out" \
  && ! grep -qF 'surely' "$TMP/join.out"; then
  ok "purpose-no-period-word-boundary-cut-120"
else
  not_ok "purpose-no-period-word-boundary-cut-120 (beta_len=$beta_len)"
  cat "$TMP/join.out" 2>/dev/null || true
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
