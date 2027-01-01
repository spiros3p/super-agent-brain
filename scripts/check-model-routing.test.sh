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
  cp "$ROOT/routing.json" "$TMP/routing.json"
  rm -f "$TMP"/opencode/models/*.json
  cp "$ROOT"/opencode/models/*.json "$TMP/opencode/models/"
  cp "$ROOT"/dsh/models/*.yml "$TMP/dsh/models/"
  cp "$HERE/check-model-routing.sh" "$TMP/scripts/check-model-routing.sh"
  cp "$HERE/generate-routing-table.sh" "$TMP/scripts/generate-routing-table.sh"
  cp "$HERE/conf-lib.sh" "$TMP/scripts/conf-lib.sh"
  rm -f "$TMP/scripts/workspace.conf" "$TMP/sabo.toml"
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
# the grep-failure shim in a deleted sibling suite).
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
#    (audit-p0 B5: the table is generated, so a hand-inserted row now fails
#    the generated-table drift check instead — expected, by design.)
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
expect_fail "dsh-seat-row" "routing table drift" "first difference"

# 8. extra column before Default: header-driven lookup still hits the right
#    cells semantically, but the generated format is fixed now, so the
#    committed section drifts from generator output (audit-p0 B5).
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
expect_fail "extra-notes-column" "routing table drift" "first difference"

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

# 14b. Smoke lane moved to opencode-go (2026-12-29): no lane file uses the
# free-Zen `opencode` provider anymore, so the probe never names it (the
# opencode-go + nvidia closures in 14a still fail the run).
probe_rc=0
probe_out="$(ALLOW_NETWORK=1 CHECK_MODEL_ROUTING_PROBE_OPENCODE=http://127.0.0.1:9 CHECK_MODEL_ROUTING_PROBE_OPENCODE_GO=http://127.0.0.1:9/models CHECK_MODEL_ROUTING_PROBE_NVIDIA=http://127.0.0.1:9/models bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || probe_rc=$?
if [ "$probe_rc" -ne 0 ] && ! printf '%s' "$probe_out" | grep -qF "probe: provider opencode endpoint"; then
  echo "ok: allow-network-no-opencode-provider-probe"; PASS=$((PASS+1))
else
  echo "NOT OK: allow-network-no-opencode-provider-probe (rc=$probe_rc): $probe_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 15. missing routing.json fails closed (checker gate, exit 1).
rm -f "$TMP/routing.json"
expect_fail "routing-json-missing" "routing.json" "missing or malformed"

# 16. malformed routing.json fails closed.
printf 'not json at all\n' >"$TMP/routing.json"
expect_fail "routing-json-malformed" "routing.json" "missing or malformed"

# 17. routing.json orchestrator drift vs dsh orchestrator.yml fails.
jq '.orchestrator.model = "other-model"' "$TMP/routing.json" >"$TMP/rc.json"
mv "$TMP/rc.json" "$TMP/routing.json"
expect_fail "routing-json-orchestrator-drift" "routing.json orchestrator model" "does not match dsh/models/orchestrator.yml"

# 17b. routing.json orchestrator variant drift vs dsh reasoningEffort fails,
# naming both values.
jq '.orchestrator.variant = "low"' "$TMP/routing.json" >"$TMP/rc.json"
mv "$TMP/rc.json" "$TMP/routing.json"
expect_fail "routing-json-variant-drift" "orchestrator variant (low)" "reasoningEffort (high)"

# 17c. missing-config schema cases (no hard-coded fallback exists any
# more): empty required array and string-typed array both fail closed.
jq '.thinking_variant_models = []' "$TMP/routing.json" >"$TMP/rc.json"
mv "$TMP/rc.json" "$TMP/routing.json"
expect_fail "routing-json-empty-thinking-array" "routing.json" "missing or malformed"
jq '.allowed_providers = "opencode-go"' "$TMP/routing.json" >"$TMP/rc.json"
mv "$TMP/rc.json" "$TMP/routing.json"
expect_fail "routing-json-string-providers" "routing.json" "missing or malformed"
# No fallback literals may remain in the lib (routing.json is the only home).
if grep -q '_DR_FB_' "$TMP/scripts/conf-lib.sh"; then
  echo "NOT OK: no-fallback-literals (_DR_FB_ present in conf-lib.sh)"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: no-fallback-literals"; PASS=$((PASS+1))
fi
reset

# 17d. thinking-variant rule follows routing.json thinking_variant_models:
# adding the build lane model to the list makes its non-thinking variant fail.
jq '.thinking_variant_models = ["minimax-m3.1-flash", "muse-ember-1.1"]' "$TMP/routing.json" >"$TMP/rc.json"
mv "$TMP/rc.json" "$TMP/routing.json"
expect_fail "thinking-rule-follows-config" "build.json" "muse-ember-1.1" "must be thinking"

# 17e. ROUTING_JSON override: the checker's profile invariant reads the
# resolved override config, not the literal routing.json (altered
# minimal_profile_model mismatches every ROUTING.md profile row).
jq '.minimal_profile_model = "opencode-go/override-minimal-model"' "$TMP/routing.json" >"$TMP/override-routing.json"
ov_rc=0
ov_out="$(ROUTING_JSON="$TMP/override-routing.json" bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || ov_rc=$?
if [ "$ov_rc" -ne 0 ] && printf '%s' "$ov_out" | grep -qF "Minimal model must be opencode-go/override-minimal-model"; then
  echo "ok: routing-json-override-profile"; PASS=$((PASS+1))
else
  echo "NOT OK: routing-json-override-profile (rc=$ov_rc): $ov_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 17f. generator ROUTING_JSON override: emitted orchestrator row comes from
# the override config.
jq '.orchestrator.model = "alt-orch-model"' "$TMP/routing.json" >"$TMP/gen-override.json"
gen_out="$(ROUTING_JSON="$TMP/gen-override.json" bash "$TMP/scripts/generate-routing-table.sh" 2>/dev/null)" || gen_out=""
if printf '%s' "$gen_out" | grep -qF 'Orchestrator loop | dsh | `opencode-go/alt-orch-model`'; then
  echo "ok: generator-routing-json-override"; PASS=$((PASS+1))
else
  echo "NOT OK: generator-routing-json-override: $gen_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 17g. schema validation parity: malformed types (string flagship_models,
# numeric orchestrator provider) fail dr_routing_config_ok with rc 1 under
# BOTH the jq path and a python-only restricted PATH; a good config passes
# both (positive control for the restricted PATH).
jq '.flagship_models = "gemini-4-argon"' "$ROOT/routing.json" >"$TMP/bad-flagship.json"
jq '.orchestrator.provider = 42' "$ROOT/routing.json" >"$TMP/bad-provider.json"
NOPY="$TMP/nopy-bin"; mkdir -p "$NOPY"
for t in python3 dirname; do ln -s "$(command -v "$t")" "$NOPY/$t"; done
_schema_rc() { # <cfg> <jq|python>
  local cfg="$1" mode="$2" rc=0
  if [ "$mode" = "jq" ]; then
    ROUTING_JSON="$cfg" bash -c '. "$1/conf-lib.sh"; dr_routing_config_ok' _ "$TMP/scripts" 2>/dev/null || rc=$?
  else
    ROUTING_JSON="$cfg" PATH="$NOPY" "$(command -v bash)" -c '. "$1/conf-lib.sh"; dr_routing_config_ok' _ "$TMP/scripts" 2>/dev/null || rc=$?
  fi
  printf '%s' "$rc"
}
_good_jq="$(_schema_rc "$TMP/routing.json" jq)"
_good_py="$(_schema_rc "$TMP/routing.json" python)"
_flag_jq="$(_schema_rc "$TMP/bad-flagship.json" jq)"
_flag_py="$(_schema_rc "$TMP/bad-flagship.json" python)"
_prov_jq="$(_schema_rc "$TMP/bad-provider.json" jq)"
_prov_py="$(_schema_rc "$TMP/bad-provider.json" python)"
if [ "$_good_jq" = "0" ] && [ "$_good_py" = "0" ] && [ "$_flag_jq" = "1" ] && [ "$_flag_py" = "1" ] && [ "$_prov_jq" = "1" ] && [ "$_prov_py" = "1" ]; then
  echo "ok: routing-schema-parity-jq-python"; PASS=$((PASS+1))
else
  echo "NOT OK: routing-schema-parity-jq-python (good jq=$_good_jq py=$_good_py; flagship jq=$_flag_jq py=$_flag_py; provider jq=$_prov_jq py=$_prov_py)"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 18. hand-edited committed table section drifts from generated table.
sed -i 's#| Build | opencode `build` | `opencode-go/muse-ember-1.1` high |#| Build | opencode `build` | `opencode-go/muse-spark-1.3-contributor` high |#' "$TMP/ROUTING.md"
expect_fail "generated-table-drift" "routing table drift" "first difference"

# 19. lib-level: getters follow routing.json (ROUTING_JSON seam) via conf-lib.sh.
jq '.orchestrator.model = "alt-model" | .flagship_models = ["alt-flagship"]' "$ROOT/routing.json" >"$TMP/alt-routing.json"
_alt_model="$(ROUTING_JSON="$TMP/alt-routing.json" bash -c '. "$1/conf-lib.sh"; dr_routing_orchestrator_model' _ "$TMP/scripts" 2>/dev/null)"
_alt_flag="$(ROUTING_JSON="$TMP/alt-routing.json" bash -c '. "$1/conf-lib.sh"; dr_needs_reason build "opencode-go/Alt-Flagship-X"' _ "$TMP/scripts" 2>/dev/null)"
_alt_ok=0
ROUTING_JSON="$TMP/alt-routing.json" bash -c '. "$1/conf-lib.sh"; dr_routing_config_ok' _ "$TMP/scripts" 2>/dev/null && _alt_ok=1
if [ "$_alt_model" = "opencode-go/alt-model" ] && [ "$_alt_flag" = "1" ] && [ "$_alt_ok" = "1" ]; then
  echo "ok: routing-getters-follow-config"; PASS=$((PASS+1))
else
  echo "NOT OK: routing-getters-follow-config (model='$_alt_model' flag='$_alt_flag' ok=$_alt_ok)"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 19b. lib-level missing config (no fallback): getters return empty,
# dr_needs_reason with an empty flagship list triggers only for architect
# lanes (documented tradeoff), config_ok reports failure (checker gate).
_fb_out="$(ROUTING_JSON="$TMP/does-not-exist.json" bash -c '. "$1/conf-lib.sh"; dr_routing_orchestrator_model' _ "$TMP/scripts" 2>/dev/null)"
_fb_smoke="$(ROUTING_JSON="$TMP/does-not-exist.json" bash -c '. "$1/conf-lib.sh"; dr_routing_smoke_model' _ "$TMP/scripts" 2>/dev/null)"
_fb_flag="$(ROUTING_JSON="$TMP/does-not-exist.json" bash -c '. "$1/conf-lib.sh"; dr_needs_reason build "opencode-go/gemini-4-argon"' _ "$TMP/scripts" 2>/dev/null)"
_fb_arch="$(ROUTING_JSON="$TMP/does-not-exist.json" bash -c '. "$1/conf-lib.sh"; dr_needs_reason architect "opencode-go/kimi-k3.2-flash"' _ "$TMP/scripts" 2>/dev/null)"
_fb_ok=1
ROUTING_JSON="$TMP/does-not-exist.json" bash -c '. "$1/conf-lib.sh"; dr_routing_config_ok' _ "$TMP/scripts" 2>/dev/null || _fb_ok=0
if [ -z "$_fb_out" ] && [ -z "$_fb_smoke" ] && [ "$_fb_flag" = "0" ] && [ "$_fb_arch" = "1" ] && [ "$_fb_ok" = "0" ]; then
  echo "ok: routing-missing-config-empty"; PASS=$((PASS+1))
else
  echo "NOT OK: routing-missing-config-empty (out='$_fb_out' smoke='$_fb_smoke' flag='$_fb_flag' arch='$_fb_arch' ok=$_fb_ok)"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 19c. spawn budget: one clean checker run validates/loads routing.json
# once per process (cached getters) plus one jq per lane file, so total
# jq+python3 starts stay well under the bound (was 243 starts pre-cache).
SHIMBIN="$TMP/shim-bin"; mkdir -p "$SHIMBIN"
: >"$TMP/shim-count.log"
for _t in jq python3; do
  _real="$(command -v "$_t")"
  printf '#!/bin/sh\necho "%s" >>"%s"\nexec "%s" "$@"\n' "$_t" "$TMP/shim-count.log" "$_real" >"$SHIMBIN/$_t"
  chmod +x "$SHIMBIN/$_t"
done
_shim_rc=0
PATH="$SHIMBIN:$PATH" bash "$TMP/scripts/check-model-routing.sh" >"$TMP/shim.out" 2>"$TMP/shim.err" || _shim_rc=$?
_shim_n="$(wc -l <"$TMP/shim-count.log" | tr -d ' ')"
_shim_jq="$(grep -c '^jq$' "$TMP/shim-count.log" || true)"
_shim_py="$(grep -c '^python3$' "$TMP/shim-count.log" || true)"
if [ "$_shim_rc" -eq 0 ] && [ "$_shim_n" -gt 0 ] && [ "$_shim_n" -le 60 ]; then
  echo "ok: routing-spawn-budget (starts=$_shim_n jq=$_shim_jq python3=$_shim_py <= 60)"; PASS=$((PASS+1))
else
  echo "NOT OK: routing-spawn-budget (rc=$_shim_rc starts=$_shim_n jq=$_shim_jq python3=$_shim_py)"; cat "$TMP/shim.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset

# 20. sabo.toml [lanes] mirror: matching toml passes; missing toml/lanes
# WARN-only (per-workspace); mismatched build/build_fallback FAIL.
_bm="$(jq -r '.model' "$TMP/opencode/models/build.json")"
_rm="$(jq -r '.model' "$TMP/opencode/models/review.json")"
_fm="$(jq -r '.model' "$TMP/opencode/models/build-fallback.json")"
printf '[lanes]\nbuild = "%s"\nreview = "%s"\nbuild_fallback = "%s"\n' "$_bm" "$_rm" "$_fm" >"$TMP/sabo.toml"
expect_ok "sabotoml-lanes-matching" "model routing OK"
printf '[worker]\npoll_seconds = 5\n' >"$TMP/sabo.toml"
_toml_rc=0
_toml_out="$(bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || _toml_rc=$?
if [ "$_toml_rc" -eq 0 ] && printf '%s' "$_toml_out" | grep -qF "WARN: sabo.toml [lanes] build missing/empty"; then
  echo "ok: sabotoml-lanes-missing-warn"; PASS=$((PASS+1))
else
  echo "NOT OK: sabotoml-lanes-missing-warn (rc=$_toml_rc): $_toml_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset
_toml_rc=0
_toml_out="$(bash "$TMP/scripts/check-model-routing.sh" 2>&1)" || _toml_rc=$?
if [ "$_toml_rc" -eq 0 ] && printf '%s' "$_toml_out" | grep -qF "WARN: sabo.toml missing"; then
  echo "ok: sabotoml-missing-warn"; PASS=$((PASS+1))
else
  echo "NOT OK: sabotoml-missing-warn (rc=$_toml_rc): $_toml_out"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
reset
printf '[lanes]\nbuild = "opencode-go/wrong-model"\nreview = "%s"\nbuild_fallback = "%s"\n' "$_rm" "$_fm" >"$TMP/sabo.toml"
expect_fail "sabotoml-build-mismatch" "sabo.toml [lanes] build model (opencode-go/wrong-model) does not match opencode/models/build.json"
printf '[lanes]\nbuild = "%s"\nreview = "%s"\nbuild_fallback = "opencode-go/wrong-fallback"\n' "$_bm" "$_rm" >"$TMP/sabo.toml"
expect_fail "sabotoml-build-fallback-mismatch" "sabo.toml [lanes] build_fallback model (opencode-go/wrong-fallback) does not match opencode/models/build-fallback.json"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
