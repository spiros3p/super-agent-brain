#!/usr/bin/env bash
# Offline tests for scripts/check-model-routing.sh. Builds a temp root holding
# a copy of ROUTING.md, both model dirs, and the script itself; every mutation
# happens inside the temp root only. No network, no repo writes.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

TMP="$(mktemp -d /tmp/check-model-routing-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/opencode/models" "$TMP/dsh/models" "$TMP/scripts"
reset() {
  cp "$ROOT/ROUTING.md" "$TMP/ROUTING.md"
  rm -f "$TMP"/opencode/models/*.json
  cp "$ROOT"/opencode/models/*.json "$TMP/opencode/models/"
  cp "$ROOT"/dsh/models/*.yml "$TMP/dsh/models/"
  cp "$HERE/check-model-routing.sh" "$TMP/scripts/check-model-routing.sh"
  cp "$HERE/conf-lib.sh" "$TMP/scripts/conf-lib.sh"
  cp "$HERE/dispatch-rules.sh" "$TMP/scripts/dispatch-rules.sh"
  rm -f "$TMP/scripts/workspace.conf"
}
reset

PASS=0; FAIL_COUNT=0
# expect_ok <name> [stdout pattern]: check must pass, stdout must hit pattern.
expect_ok() {
  local name="$1" pat="${2:-}"
  if bash "$TMP/scripts/check-model-routing.sh" >"$TMP/$name.out" 2>"$TMP/$name.err"; then
    if [ -n "$pat" ] && ! grep -qF -- "$pat" "$TMP/$name.out"; then
      echo "NOT OK: $name passed but stdout misses: $pat"; cat "$TMP/$name.out"; FAIL_COUNT=$((FAIL_COUNT+1))
    else
      echo "ok: $name (passed as expected)"; PASS=$((PASS+1))
    fi
  else
    echo "NOT OK: $name should PASS but failed:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
  reset
}
# expect_fail <name> <stderr pattern...>: check must fail, stderr must hit all.
expect_fail() {
  local name="$1"; shift
  if bash "$TMP/scripts/check-model-routing.sh" >"$TMP/$name.out" 2>"$TMP/$name.err"; then
    echo "NOT OK: $name should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
  else
    local pat missing=0
    for pat in "$@"; do
      if ! grep -qF -- "$pat" "$TMP/$name.err"; then
        echo "NOT OK: $name failed but stderr misses: $pat"; missing=1
      fi
    done
    if [ "$missing" -eq 0 ]; then
      echo "ok: $name (failed as expected)"; PASS=$((PASS+1))
    else
      cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
    fi
  fi
  reset
}

# 1. positive: unmutated copy passes.
expect_ok "clean-copy" "model routing OK"

# 1b. missing rg fails closed with exit 64 before any check.
NORG="$TMP/norg-bin"; mkdir -p "$NORG"
for t in bash dirname; do ln -s "$(command -v "$t")" "$NORG/$t"; done
rc=0; out="$(PATH="$NORG" bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || rc=$?
if [ "$rc" -eq 64 ] && printf '%s' "$out" | grep -qF "missing rg"; then
  echo "ok: missing-rg-refused"; PASS=$((PASS+1))
else
  echo "NOT OK: missing-rg-refused (rc=$rc): $out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 1c. failing rg (exit 2) fails closed, never "model routing OK" (mirror of
# the grep-failure shim in check-brief-risk.test.sh).
FAKERG="$TMP/fakebin"; mkdir -p "$FAKERG"
printf '#!/bin/sh\nexit 2\n' >"$FAKERG/rg"; chmod +x "$FAKERG/rg"
rg_rc=0; rg_out="$(PATH="$FAKERG:$PATH" bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || rg_rc=$?
if [ "$rg_rc" -ne 0 ] && printf '%s' "$rg_out" | grep -qF "rg failed"; then
  echo "ok: rg-failure-fails-closed (exit $rg_rc)"; PASS=$((PASS+1))
else
  echo "NOT OK: rg-failure want nonzero + 'rg failed', got rc=$rg_rc out=[$rg_out]"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 2. review-fallback.json variant not thinking on a minimax-m3.1-flash lane.
jq '.variant = "high"' "$TMP/opencode/models/review-fallback.json" >"$TMP/rf.json"
mv "$TMP/rf.json" "$TMP/opencode/models/review-fallback.json"
expect_fail "review-fallback-variant-high" "review-fallback.json" "must be thinking"

# 3. planning.json default model drifted from the table.
jq '.model = "opencode-go/muse-spark-1.3-contributor"' "$TMP/opencode/models/planning.json" >"$TMP/pl.json"
mv "$TMP/pl.json" "$TMP/opencode/models/planning.json"
expect_fail "planning-default-drift" "Hard planning default"

# 4. a lane row removed from the table copy.
sed -i '/^| Audits |/d' "$TMP/ROUTING.md"
expect_fail "audits-row-removed" "Audits" "no row in ROUTING.md routing table"

# 5. lane file deleted.
rm "$TMP/opencode/models/build-fallback.json"
expect_fail "build-fallback-missing" "build-fallback.json" "lane file missing or invalid JSON"

# 6. lane file corrupted into invalid JSON.
printf 'not json at all\n' >"$TMP/opencode/models/seo.json"
expect_fail "seo-invalid-json" "seo.json" "lane file missing or invalid JSON"

# 6b. designer row removed from the table copy.
sed -i '/^| Designer |/d' "$TMP/ROUTING.md"
expect_fail "designer-row-removed" "Designer" "no row in ROUTING.md routing table"

# 6c. tester row removed from the table copy.
sed -i '/^| Tester |/d' "$TMP/ROUTING.md"
expect_fail "tester-row-removed" "Tester" "no row in ROUTING.md routing table"

# 6d. designer.json default model drifted from the table.
jq '.model = "opencode-go/muse-spark-1.3-contributor"' "$TMP/opencode/models/designer.json" >"$TMP/d.json"
mv "$TMP/d.json" "$TMP/opencode/models/designer.json"
expect_fail "designer-default-drift" "Designer" "table/lane mismatch"

# 6e. tester-fallback.json deleted.
rm "$TMP/opencode/models/tester-fallback.json"
expect_fail "tester-fallback-missing" "tester-fallback.json" "lane file missing or invalid JSON"

# 6f. designer-fallback.json corrupted into invalid JSON.
printf 'not json at all\n' >"$TMP/opencode/models/designer-fallback.json"
expect_fail "designer-fallback-invalid" "designer-fallback.json" "lane file missing or invalid JSON"

# 6g. tester.json fallback-cell drift (fallback model changed, table unchanged).
jq '.model = "nvidia/moonshotai/kimi-k3.1-pro"' "$TMP/opencode/models/tester-fallback.json" >"$TMP/tf.json"
mv "$TMP/tf.json" "$TMP/opencode/models/tester-fallback.json"
expect_fail "tester-fallback-drift" "Tester" "fallback-1"

# 6h. same-family GLM builder/reviewer pair fails family diversity.
jq '.model = "opencode-go/glm-5.3-flash"' "$TMP/opencode/models/build.json" >"$TMP/glm-b.json"
mv "$TMP/glm-b.json" "$TMP/opencode/models/build.json"
jq '.model = "opencode-go/glm-5.3-flash"' "$TMP/opencode/models/review.json" >"$TMP/glm-r.json"
mv "$TMP/glm-r.json" "$TMP/opencode/models/review.json"
expect_fail "glm-same-family" "same family as the builder (glm)"

# 7. a future dsh-seat row must not fail as an unknown opencode role.
python3 - "$TMP/ROUTING.md" <<'PY'
import sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()
row = "| Headless digest | dsh | `opencode-go/deepseek-v4.1-flash` high | `nvidia/minimaxai/minimax-m3.1-flash` high | queue |"
head = next(n for n, l in enumerate(lines) if l.strip() == "## Routing table")
end = next((n for n in range(head + 1, len(lines)) if lines[n].startswith("## ")), len(lines))
last = max(n for n in range(head + 1, end) if lines[n].startswith("|"))
lines.insert(last + 1, row)
open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
expect_ok "dsh-seat-row" "model routing OK"

# 8. extra column before Default: header-driven lookup still hits the right cells.
python3 - "$TMP/ROUTING.md" <<'PY'
import sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()
head = next(n for n, l in enumerate(lines) if l.strip() == "## Routing table")
end = next((n for n in range(head + 1, len(lines)) if lines[n].startswith("## ")), len(lines))
for n in range(head + 1, end):
    line = lines[n]
    if not line.startswith("|"):
        continue
    c = [x.strip() for x in line.strip().strip("|").split("|")]
    if c[0] == "Role":
        c = c[:2] + ["Notes"] + c[2:]
    else:
        c = c[:2] + ["-"] + c[2:]
    lines[n] = "| " + " | ".join(c) + " |"
open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
expect_ok "extra-notes-column" "model routing OK"

# 9. custom provider via workspace.conf ALLOWED_PROVIDERS.
printf '# ALLOWED_PROVIDERS=acme\n' >"$TMP/scripts/workspace.conf"
printf '{"agent":"build","model":"acme/m1","variant":"high"}\n' >"$TMP/opencode/models/extra-custom.json"
expect_ok "custom-provider-allowed" "model routing OK"
printf '# WORKSPACE_SLUG=test\n' >"$TMP/scripts/workspace.conf"
printf '{"agent":"build","model":"acme/m1","variant":"high"}\n' >"$TMP/opencode/models/extra-custom.json"
expect_fail "custom-provider-unlisted" "extra-custom.json" "model provider not allowed"

# 10. verified-minimal profile section removed entirely.
python3 - "$TMP/ROUTING.md" <<'PY'
import sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()
head = next(n for n, l in enumerate(lines) if l.strip() == "## Verified-minimal profile")
end = next((n for n in range(head + 1, len(lines)) if lines[n].startswith("## ")), len(lines))
del lines[head:end]
open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY
expect_fail "profile-section-missing" "verified-minimal profile" "not found"

# 11. profile row with wrong minimal model.
sed -i 's#^| Build | `opencode-go/deepseek-v4.1-flash` |$#| Build | `opencode-go/kimi-k3.2-flash` |#' "$TMP/ROUTING.md"
expect_fail "profile-row-wrong-model" "verified-minimal profile: Build: Minimal model must be opencode-go/deepseek-v4.1-flash"

# 12. profile row missing a lane.
sed -i '/^| Build | `opencode-go\/deepseek-v4.1-flash` |$/d' "$TMP/ROUTING.md"
expect_fail "profile-row-missing-lane" "verified-minimal profile: missing lane row: Build"

# 12b. per-slug verification row missing a distinct routing-table slug.
sed -i '/^| `opencode-go\/muse-ember-1.1` |/d' "$TMP/ROUTING.md"
expect_fail "profile-verification-missing-slug" "profile-verification: missing slug row: opencode-go/muse-ember-1.1"

# 12c. per-slug verification row with bogus status.
sed -i 's#^| `opencode-go/deepseek-v4.1-flash` | verified |#| `opencode-go/deepseek-v4.1-flash` | bogus |#' "$TMP/ROUTING.md"
expect_fail "profile-verification-bogus-status" "profile-verification: opencode-go/deepseek-v4.1-flash: status must be verified|unverified (got bogus)"

# 12d. verified on a non-minimal slug fails (verified implies minimal slug).
sed -i 's#^| `opencode-go/muse-ember-1.1` | unverified |#| `opencode-go/muse-ember-1.1` | verified |#' "$TMP/ROUTING.md"
expect_fail "profile-verification-nonminimal-verified" "profile-verification: opencode-go/muse-ember-1.1: status verified allowed only for minimal-profile slug opencode-go/deepseek-v4.1-flash"

# 13. ALLOW_NETWORK unset passes on fixtures (offline default unchanged).
probe_rc=0
probe_out="$(env -u ALLOW_NETWORK bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || probe_rc=$?
if [ "$probe_rc" -eq 0 ] && printf '%s' "$probe_out" | grep -qF "model routing OK" && ! printf '%s' "$probe_out" | grep -qF "probe:"; then
  echo "ok: allow-network-unset-offline"; PASS=$((PASS+1))
else
  echo "NOT OK: allow-network-unset-offline (rc=$probe_rc): $probe_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 14. ALLOW_NETWORK=1 with probe bases overridden to a closed local port fails,
# naming the provider and endpoint.
probe_rc=0
probe_out="$(ALLOW_NETWORK=1 CHECK_MODEL_ROUTING_PROBE_OPENCODE_GO=http://127.0.0.1:9/models CHECK_MODEL_ROUTING_PROBE_NVIDIA=http://127.0.0.1:9/models bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || probe_rc=$?
if [ "$probe_rc" -ne 0 ] && printf '%s' "$probe_out" | grep -qF "probe: provider opencode-go endpoint http://127.0.0.1:9/models unreachable" && printf '%s' "$probe_out" | grep -qF "probe: provider nvidia endpoint http://127.0.0.1:9/models unreachable"; then
  echo "ok: allow-network-closed-probe-fails"; PASS=$((PASS+1))
else
  echo "NOT OK: allow-network-closed-probe-fails (rc=$probe_rc): $probe_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 14b. ALLOW_NETWORK=1 with the opencode (free-Zen smoke lane) probe overridden
# to a closed local port fails, naming provider opencode.
probe_rc=0
probe_out="$(ALLOW_NETWORK=1 CHECK_MODEL_ROUTING_PROBE_OPENCODE=http://127.0.0.1:9 CHECK_MODEL_ROUTING_PROBE_OPENCODE_GO=http://127.0.0.1:9/models CHECK_MODEL_ROUTING_PROBE_NVIDIA=http://127.0.0.1:9/models bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || probe_rc=$?
if [ "$probe_rc" -ne 0 ] && printf '%s' "$probe_out" | grep -qF "probe: provider opencode endpoint http://127.0.0.1:9 unreachable"; then
  echo "ok: allow-network-closed-probe-fails-opencode"; PASS=$((PASS+1))
else
  echo "NOT OK: allow-network-closed-probe-fails-opencode (rc=$probe_rc): $probe_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
