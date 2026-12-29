#!/usr/bin/env bash
# Offline tests for scripts/delivery-receipt.sh: temp state dirs with
# fixture ledgers, deterministic, no network. Covers full evidence,
# unverified outcome, missing outcome/sidecar, mismatch, vocabulary
# discipline (no verified/passed tokens for absent evidence),
# latest-wins, usage exits, default out path + dir mode.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECEIPT="$HERE/delivery-receipt.sh"

TMP="$(mktemp -d /tmp/delivery-receipt-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3 in $2)"; fi; }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3 in $2)"; else ok "$1"; fi; }
# Vocabulary guard: no standalone verified/passed token anywhere.
vocab_clean() { # <file>
  ! grep -iwqE 'verified|passed' "$1"
}

ST="$TMP/state"
mkdir -p "$ST"
printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class\n' >"$ST/review-outcomes.tsv"
printf 'ts_epoch\tticket\trepo\thead_sha\tconfigured\tas_run\tverdict\n' >"$ST/review-model-checks.tsv"

rc=0
build() { # <ticket> <repo> <head> <out>
  rc=0
  bash "$RECEIPT" --ticket "$1" --repo "$2" --head "$3" --state-dir "$ST" --out "$4" >"$TMP/out" 2>"$TMP/err" || rc=$?
}

# Full evidence: ok outcome (marker) + as-run ok -> state verified,
# no Not checked section at all.
printf '1\t2026-01-01T00:00:01Z\tt-full\thead1\tok\tprov/mod\treview\tmarker\n' >>"$ST/review-outcomes.tsv"
printf '1\tt-full\towner/repo\thead1\tprov/mod\tprov/mod\tok\n' >>"$ST/review-model-checks.tsv"
build t-full owner/repo head1 "$TMP/full.md"
eq "full-exit-0" "$rc" "0"
has "full-title" "$TMP/full.md" "# Delivery receipt — t-full"
has "full-verdict-ok" "$TMP/full.md" "verdict: ok"
has "full-model-verified" "$TMP/full.md" "reviewer model: prov/mod (as-run prov/mod, state verified)"
lacks "full-no-notchecked-section" "$TMP/full.md" "Not checked:"
has "full-acceptance-outcome" "$TMP/full.md" "- outcome row: ok (evidence_class marker)"
has "full-acceptance-asrun" "$TMP/full.md" "- as-run row: ok (served model prov/mod)"
lacks "full-no-passed" "$TMP/full.md" "passed"

# Unverified outcome: evidence class named; model state not checked
# (sidecar row exists but verdict unknown, no as-run model).
printf '2\t2026-01-01T00:00:02Z\tt-unv\thead2\tunverified\tprov/mod\treview\trc-nonzero\n' >>"$ST/review-outcomes.tsv"
printf '2\tt-unv\towner/repo\thead2\tprov/mod\t\tunknown\n' >>"$ST/review-model-checks.tsv"
build t-unv owner/repo head2 "$TMP/unv.md"
eq "unv-exit-0" "$rc" "0"
has "unv-verdict-class" "$TMP/unv.md" "verdict: unverified (rc-nonzero)"
has "unv-model-notchecked" "$TMP/unv.md" "(as-run not checked, state not checked)"
has "unv-notchecked-asrun" "$TMP/unv.md" "- as-run unknown (no usable served-model evidence)"
lacks "unv-no-outcome-notchecked" "$TMP/unv.md" "- no outcome row"
if vocab_clean "$TMP/unv.md"; then ok "unv-vocab-clean"; else bad "unv-vocab-clean (verified/passed token present)"; cat "$TMP/unv.md"; fi

# Missing outcome + missing sidecar: verdict not checked, both absent
# items named, model line not checked.
build t-absent owner/repo headX "$TMP/absent.md"
eq "absent-exit-0" "$rc" "0"
has "absent-verdict" "$TMP/absent.md" "verdict: not checked (no outcome row)"
has "absent-model-line" "$TMP/absent.md" "reviewer model: not checked (as-run not checked, state not checked)"
has "absent-notchecked-outcome" "$TMP/absent.md" "- no outcome row for ticket+head"
has "absent-notchecked-asrun" "$TMP/absent.md" "- no as-run row for ticket+head"
if vocab_clean "$TMP/absent.md"; then ok "absent-vocab-clean"; else bad "absent-vocab-clean"; cat "$TMP/absent.md"; fi

# Outcome present but sidecar missing entirely for this ticket+head.
printf '3\t2026-01-01T00:00:03Z\tt-nosasrun\thead3\tok\tprov/mod\treview\tmarker\n' >>"$ST/review-outcomes.tsv"
build t-nosasrun owner/repo head3 "$TMP/nosasrun.md"
has "nosasrun-model-notchecked" "$TMP/nosasrun.md" "(as-run not checked, state not checked)"
has "nosasrun-notchecked-line" "$TMP/nosasrun.md" "- no as-run row for ticket+head"
if vocab_clean "$TMP/nosasrun.md"; then ok "nosasrun-vocab-clean"; else bad "nosasrun-vocab-clean"; cat "$TMP/nosasrun.md"; fi

# Mismatch: stated as refusal-grade acceptance fact, state mismatch,
# no Not checked entry for it, no verified wording anywhere.
printf '4\t2026-01-01T00:00:04Z\tt-mismatch\thead4\tok\tprov/mod\treview\tmarker\n' >>"$ST/review-outcomes.tsv"
printf '4\tt-mismatch\towner/repo\thead4\tprov/mod\tprov/other\tmismatch\n' >>"$ST/review-model-checks.tsv"
build t-mismatch owner/repo head4 "$TMP/mismatch.md"
has "mismatch-state" "$TMP/mismatch.md" "(as-run prov/other, state mismatch)"
has "mismatch-acceptance-fact" "$TMP/mismatch.md" "- as-run mismatch: served 'prov/other' != configured 'prov/mod'"
lacks "mismatch-no-notchecked" "$TMP/mismatch.md" "Not checked:"
if vocab_clean "$TMP/mismatch.md"; then ok "mismatch-vocab-clean"; else bad "mismatch-vocab-clean"; cat "$TMP/mismatch.md"; fi

# Latest-wins: a later unverified outcome row supersedes an earlier ok
# (and a later sidecar mismatch supersedes hitherto-ok evidence).
printf '5\t2026-01-01T00:00:05Z\tt-full\thead1\tunverified\tprov/mod\treview\tmissing\n' >>"$ST/review-outcomes.tsv"
build t-full owner/repo head1 "$TMP/full-latest.md"
has "latest-unverified-wins" "$TMP/full-latest.md" "verdict: unverified (missing)"

# Legacy 7-column outcome row (no evidence_class) tolerated.
printf '1700000006\t2026-01-01T00:00:06Z\tt-legacy\thead6\tok\tprov/mod\treview\n' >>"$ST/review-outcomes.tsv"
build t-legacy owner/repo head6 "$TMP/legacy.md"
has "legacy-verdict-ok" "$TMP/legacy.md" "verdict: ok"
has "legacy-acceptance-noclass" "$TMP/legacy.md" "- outcome row: ok (no evidence class recorded)"

# Default out path: <state>/runs/<slug>__<ticket>/receipt.md, dir 0700.
rc=0
bash "$RECEIPT" --ticket t-full --repo owner/repo --head head1 --state-dir "$ST" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "default-out-exit-0" "$rc" "0"
if [ -f "$ST/runs/owner__repo__t-full/receipt.md" ]; then ok "default-out-path"; else bad "default-out-path (missing $ST/runs/owner__repo__t-full/receipt.md)"; fi
_mode="$(stat -c '%a' "$ST/runs/owner__repo__t-full" 2>/dev/null || true)"
eq "default-out-dir-0700" "$_mode" "700"

# Usage errors exit 2.
rc=0; bash "$RECEIPT" --ticket t1 >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "missing-repo-head-exit-2" "$rc" "2"
rc=0; bash "$RECEIPT" --bogus x >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "unknown-arg-exit-2" "$rc" "2"
# Every value-taking flag with its value missing (last arg) exits 2
# with a stderr message — never a parameter-expansion abort (rc 1).
for _flag in --ticket --repo --head --state-dir --out; do
  rc=0; bash "$RECEIPT" "$_flag" >"$TMP/out" 2>"$TMP/err" || rc=$?
  eq "missing-value-${_flag#--}-exit-2" "$rc" "2"
  has "missing-value-${_flag#--}-stderr" "$TMP/err" "$_flag needs a value"
done
rc=0; bash "$RECEIPT" --ticket t1 --repo >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "missing-value-trailing-repo-exit-2" "$rc" "2"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
