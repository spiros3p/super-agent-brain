#!/usr/bin/env bash
# Offline black-box tests for v1 step 8a: C5 wrapper-bound reviews + E7
# local-verify-at-head merge evidence. Hermetic: temp platform root +
# local bare origin + stub opencode/gh. No network, no real executor.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL_ROOT="$(cd "$HERE/.." && pwd -P)"
PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got [$2] want [$3])"; fi; }

TMP="$(mktemp -d /tmp/governance8a-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

ROOT="$TMP/root"
mkdir -p "$ROOT/scripts" "$ROOT/opencode/models"
for f in opencode-exec.sh main-dir.sh check-brief-secrets.sh trust-preamble.txt conf-lib.sh dispatch-rules.sh scripted-commit.sh env-lib.sh ledger-lib.sh queue-lib.sh exec-facts.sh exec-sync.sh exec-outcome.sh exec-spawn.sh secret-registry.sh pr-gate.sh pr-merge.sh gh-agent.sh; do
  cp "$HERE/$f" "$ROOT/scripts/$f"
done
cp "$REAL_ROOT/routing.json" "$ROOT/routing.json"
cp "$REAL_ROOT/opencode/models/build.json" "$ROOT/opencode/models/build.json"
cp "$REAL_ROOT/opencode/models/review.json" "$ROOT/opencode/models/review.json"
_slug="$(basename "$ROOT" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_' | sed 's/_$//')"
printf '# WORKSPACE_SLUG=testroot\n# VERIFY_CMD_%s=true\n' "$_slug" >"$ROOT/scripts/workspace.conf"
printf '{}\n' >"$TMP/auth.json"
mkdir -p "$TMP/glclean"; printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/glclean/gitleaks"; chmod +x "$TMP/glclean/gitleaks"
export PATH="$TMP/glclean:$PATH"

git init -q --bare "$TMP/origin.git"
git init -q "$ROOT"
git -C "$ROOT" config user.email "test@example.com"
git -C "$ROOT" config user.name "test"
git -C "$ROOT" checkout -qb main
printf 'base line\n' >"$ROOT/file.txt"
git -C "$ROOT" add -A; git -C "$ROOT" commit -qm init
git -C "$ROOT" remote add origin "$TMP/origin.git"
git -C "$ROOT" push -q -u origin main
git -C "$TMP/origin.git" symbolic-ref HEAD refs/heads/main
git -C "$ROOT" fetch -q origin

# Ticket branches with one unique commit each (recorded base = main).
for _t in t-c5a t-c5r t-c5m t-c5unbind t-c5nowrite; do
  git -C "$ROOT" checkout -qb "opencode/$_t" main
  printf 'unique-%s-change\n' "$_t" >>"$ROOT/file.txt"
  git -C "$ROOT" add file.txt; git -C "$ROOT" commit -qm "work $_t"
  git -C "$ROOT" config "branch.opencode/$_t.opencodeBase" main
done
git -C "$ROOT" checkout -q main
# Oversized-diff ticket branch for the C5 truncation case.
git -C "$ROOT" checkout -qb opencode/t-c5big main
python3 -c "open('$ROOT/bigfile.txt','w').write('x'*70000 + '\n')"
git -C "$ROOT" add bigfile.txt; git -C "$ROOT" commit -qm "big work"
git -C "$ROOT" config "branch.opencode/t-c5big.opencodeBase" main
git -C "$ROOT" checkout -q main

cat >"$TMP/stub-opencode.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${STUB_PROMPT_LOG:?missing STUB_PROMPT_LOG}"
case "${STUB_REVIEW_MODE:-approve}" in
  move)
    git commit --allow-empty -qm "moved mid-review" >/dev/null 2>&1 || true
    printf 'findings look fine\nSABO_RESULT status=approved\n' ;;
  reject)
    printf 'Must fix the unique change\nSABO_RESULT status=rejected\n' ;;
  unbind)
    rm -f "$OPENCODE_EXEC_STATE/runs/platform__t-c5unbind/review-bound-head" 2>/dev/null || true
    printf 'findings look fine\nSABO_RESULT status=approved\n' ;;
  buildjunk)
    mkdir -p node_modules/pkg; printf 'junk\n' >node_modules/pkg/index.js
    printf 'build junk work\n' >>file.txt ;;
  build)
    printf 'build work\n' >>file.txt ;;
  *)
    printf 'findings look fine\nSABO_RESULT status=approved\n' ;;
esac
exit 0
EOF
chmod +x "$TMP/stub-opencode.sh"
export OPENCODE_BIN="$TMP/stub-opencode.sh" OPENCODE_AUTH_FILE="$TMP/auth.json"
export OPENCODE_EXEC_STATE="$TMP/state"
export STUB_PROMPT_LOG="$TMP/prompt.log"
: >"$STUB_PROMPT_LOG"

run_review() { # <ticket> <mode>: dispatch review lane; echoes rc via global last_rc
  local _t="$1" _mode="$2" _rc=0
  : >"$STUB_PROMPT_LOG"
  STUB_REVIEW_MODE="$_mode" bash "$ROOT/scripts/opencode-exec.sh" --lane review --ticket "$_t" --dir "$ROOT" --task-class review -- "Scope: root file.txt
review $_t" >"$TMP/run.out" 2>"$TMP/run.err" || _rc=$?
  last_rc="$_rc"
}
last_row() { awk -F'\t' -v t="$1" '$3==t {r=$0} END {print r}' "$TMP/state/review-outcomes.tsv" 2>/dev/null || true; }

# --- C5 approve: injected diff judged, verdict bound to dispatch head ---
_bound_a="$(git -C "$ROOT" rev-parse "refs/heads/opencode/t-c5a^{commit}")"
run_review t-c5a approve
eq "c5-approve-rc0" "$last_rc" "0"
if grep -qF "unique-t-c5a-change" "$STUB_PROMPT_LOG"; then ok "c5-diff-injected-into-brief"; else bad "c5-diff-injected-into-brief: prompt lacks diff"; cat "$STUB_PROMPT_LOG"; fi
if grep -qF "[SABO REVIEW DIFF bound_head=$_bound_a" "$STUB_PROMPT_LOG"; then ok "c5-bound-head-in-brief"; else bad "c5-bound-head-in-brief"; fi
_row="$(last_row t-c5a)"
case "$_row" in
  *"$_bound_a"*$'\t'"ok"*$'\t'"wrapper-bound") ok "c5-approve-row-ok-wrapper-bound" ;;
  *) bad "c5-approve-row-ok-wrapper-bound (row=[$_row])" ;;
esac
eq "c5-bound-file" "$(cat "$TMP/state/runs/platform__t-c5a/review-bound-head" 2>/dev/null | tr -d ' ')" "$_bound_a"
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- C5 reject: outcome rejected (step-7 loop consumes this row) ---
run_review t-c5r reject
eq "c5-reject-rc0" "$last_rc" "0"
_row="$(last_row t-c5r)"
case "$_row" in
  *$'\t'"rejected"*$'\t'"wrapper-bound") ok "c5-reject-row-rejected-wrapper-bound" ;;
  *) bad "c5-reject-row-rejected-wrapper-bound (row=[$_row])" ;;
esac
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- C5 head moved mid-review: unverified mechanic loss ---
_bound_m="$(git -C "$ROOT" rev-parse "refs/heads/opencode/t-c5m^{commit}")"
run_review t-c5m move
if [ "$last_rc" != "0" ]; then ok "c5-headmoved-rc-nonzero"; else bad "c5-headmoved-rc-nonzero (rc=0)"; fi
_row="$(last_row t-c5m)"
case "$_row" in
  *$'\t'"unverified"*$'\t'"head-moved") ok "c5-headmoved-row-unverified-head-moved" ;;
  *) bad "c5-headmoved-row-unverified-head-moved (row=[$_row])" ;;
esac
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- C5 bound file deleted mid-run: new-format verdict unverified ---
run_review t-c5unbind unbind
if [ "$last_rc" != "0" ]; then ok "c5-unbind-rc-nonzero"; else bad "c5-unbind-rc-nonzero (rc=0)"; fi
_row="$(last_row t-c5unbind)"
case "$_row" in
  *$'\t'"unverified"*$'\t'"missing-bound") ok "c5-unbind-row-unverified-missing-bound" ;;
  *) bad "c5-unbind-row-unverified-missing-bound (row=[$_row])" ;;
esac
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- C5 bound head unwritable at dispatch: die before spawn ---
mkdir -p "$TMP/state/runs/platform__t-c5nowrite/review-bound-head"
run_review t-c5nowrite approve
if [ "$last_rc" != "0" ] && [ ! -s "$STUB_PROMPT_LOG" ]; then ok "c5-nowrite-dies-before-spawn"; else bad "c5-nowrite-dies-before-spawn (rc=$last_rc prompt=[$(cat "$STUB_PROMPT_LOG" 2>/dev/null | head -c 120)])"; fi
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- C5 truncation: oversized diff -> marker + complete file list ---
run_review t-c5big approve
eq "c5-truncated-rc0" "$last_rc" "0"
if grep -qF "[SABO_DIFF_TRUNCATED" "$STUB_PROMPT_LOG" && grep -qx "bigfile.txt" "$STUB_PROMPT_LOG"; then
  ok "c5-truncated-marker-and-file-list"
else
  bad "c5-truncated-marker-and-file-list"; grep -c SABO_DIFF_TRUNCATED "$STUB_PROMPT_LOG" || true
fi
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- Legacy SABO_FILES-era rows still readable by pr-gate readers ---
. "$ROOT/scripts/pr-gate.sh"
mkdir -p "$TMP/legacy-state"
{
  printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class\n'
  printf '1\t2026-01-01T00:00:00Z\tlegacy-t\t%s\tok\tprov/legacy-model\treview\tmarker\n' "$_bound_a"
} >"$TMP/legacy-state/review-outcomes.tsv"
eq "legacy-marker-row-readable" "$(prgate_review_outcome "$TMP/legacy-state" legacy-t "$_bound_a" 2>/dev/null || true)" "prov/legacy-model"
{
  printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\n'
  printf '1\t2026-01-01T00:00:00Z\tlegacy-7\t%s\tok\tprov/seven\treview\n' "$_bound_a"
} >"$TMP/legacy-state/review-outcomes.tsv"
eq "legacy-7col-row-readable" "$(prgate_review_outcome "$TMP/legacy-state" legacy-7 "$_bound_a" 2>/dev/null || true)" "prov/seven"

# --- E7 evidence production: wrapper binds verify=pass to final head ---
STUB_REVIEW_MODE=build bash "$ROOT/scripts/opencode-exec.sh" --lane build --ticket t-e7build --dir "$ROOT" --task-class build -- "build e7 verify check" >"$TMP/run.out" 2>"$TMP/run.err" || true
_e7_tip="$(git -C "$ROOT" rev-parse "refs/heads/opencode/t-e7build^{commit}" 2>/dev/null || true)"
if awk -F'\t' -v h="$_e7_tip" '$6==h && $3=="t-e7build" && $7=="pass" {f=1} END {exit !f}' "$TMP/state/verify-outcomes.tsv" 2>/dev/null; then
  ok "e7-wrapper-verify-outcome-bound-to-head"
else
  bad "e7-wrapper-verify-outcome-bound-to-head (tip=$_e7_tip)"; cat "$TMP/state/verify-outcomes.tsv" 2>/dev/null; cat "$ROOT/scripts/workspace.conf"; cat "$TMP/run.err"
fi
git -C "$ROOT" checkout -q main 2>/dev/null || true

# --- E7 writer: verify pass on a commit-blocked build is NOT pass evidence ---
_junk_rc=0
STUB_REVIEW_MODE=buildjunk bash "$ROOT/scripts/opencode-exec.sh" --lane build --ticket t-e7junk --dir "$ROOT" --task-class build -- "build junk check" >"$TMP/run.out" 2>"$TMP/run.err" || _junk_rc=$?
if [ "$_junk_rc" != "0" ]; then ok "e7-junk-dispatch-rc-nonzero"; else bad "e7-junk-dispatch-rc-nonzero (rc=0)"; cat "$TMP/run.err"; fi
if awk -F'\t' '$3=="t-e7junk" && $7=="pass" {bad=1} END {exit bad}' "$TMP/state/verify-outcomes.tsv" 2>/dev/null; then
  ok "e7-junk-no-pass-row-on-blocked-commit"
else
  bad "e7-junk-no-pass-row-on-blocked-commit"; grep -F t-e7junk "$TMP/state/verify-outcomes.tsv" 2>/dev/null; cat "$TMP/run.err"
fi
git -C "$ROOT" checkout -q main 2>/dev/null || true
git -C "$ROOT" clean -fdq node_modules 2>/dev/null || true

# --- E7 reader: latest verify row wins; headless pass cannot override a fail row ---
mkdir -p "$TMP/mixed-state/runs/platform__t-mix"
printf 'verify=pass verify_turns=0\n' >"$TMP/mixed-state/runs/platform__t-mix/last-run.txt"
{
  printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
  printf '1\t2026-01-01T00:00:00Z\tt-mix\tbuild\tplatform\t0\t%s\n' "$_bound_a"
} >"$TMP/mixed-state/dispatch-outcomes.tsv"
{
  printf 'ts_epoch\tts_iso\tticket\trepo\tlane\thead_sha\tverify\n'
  printf '1\t2026-01-01T00:00:00Z\tt-mix\tplatform\tbuild\t%s\tpass\n' "$_bound_a"
  printf '2\t2026-01-01T00:00:01Z\tt-mix\tplatform\tbuild\t%s\tfail\n' "$_bound_a"
} >"$TMP/mixed-state/verify-outcomes.tsv"
if prgate_verify_evidence "$TMP/mixed-state" t-mix "$_bound_a" "" 2>/dev/null; then
  bad "e7-reader-latest-fail-row-refuses-despite-headless-pass"
else
  ok "e7-reader-latest-fail-row-refuses-despite-headless-pass"
fi
printf '3\t2026-01-01T00:00:02Z\tt-mix\tplatform\tbuild\t%s\tpass\n' "$_bound_a" >>"$TMP/mixed-state/verify-outcomes.tsv"
if prgate_verify_evidence "$TMP/mixed-state" t-mix "$_bound_a" "" 2>/dev/null; then
  ok "e7-reader-latest-pass-row-allows"
else
  bad "e7-reader-latest-pass-row-allows"
fi

# --- E7 merge gate black-box: pr-merge with stub gh, no CI, no ruleset ---
# Owner/repo = this workspace's real origin (prgate repo-key resolution
# maps it to the 'platform' dispatch key).
_REPO="$(git -C "$REAL_ROOT" remote get-url origin 2>/dev/null | sed 's/\.git$//; s|.*github.com[:/]||')"
[ -n "$_REPO" ] || _REPO="org/repo"
_HEAD="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
_HEAD2="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
ESTATE="$TMP/e7state"; mkdir -p "$ESTATE"
seed_e7() { # <verify-result> <head-for-rows>
  local _vr="$1" _h="$2"
  {
    printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk\n'
    printf '1\t2026-01-01T00:00:00Z\treview\tplan\tprov/review-model\t-\tt-e7\treview\t-\tplatform\t%s\tnone\n' "$ROOT"
    printf '2\t2026-01-01T00:00:01Z\tbuild\tbuild\tprov/build-model\t-\tt-e7\tbuild\t-\tplatform\t%s\tnone\n' "$ROOT"
  } >"$ESTATE/dispatch-log.tsv"
  {
    printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'
    printf '3\t2026-01-01T00:00:02Z\tt-e7\tbuild\tplatform\t0\t%s\n' "$_h"
  } >"$ESTATE/dispatch-outcomes.tsv"
  {
    printf 'ts_epoch\tts_iso\tticket\trepo\tlane\thead_sha\tverify\n'
    printf '4\t2026-01-01T00:00:03Z\tt-e7\tplatform\tbuild\t%s\t%s\n' "$_h" "$_vr"
  } >"$ESTATE/verify-outcomes.tsv"
  {
    printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class\n'
    printf '5\t2026-01-01T00:00:04Z\tt-e7\t%s\tok\tprov/review-model\treview\twrapper-bound\n' "$_HEAD"
  } >"$ESTATE/review-outcomes.tsv"
}
cat >"$TMP/gh-stub.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_STUB_LOG:?missing GH_STUB_LOG}"
case "$*" in
  *"api repos/"*"--jq .default_branch"*) printf 'main\n' ;;
  *"api repos/"*"/rulesets"*) printf '[]\n' ;;
  *"pr view"*"mergeCommit"*) printf 'cccccccccccccccccccccccccccccccccccccccc\n' ;;
  *"pr view"*) cat "${PR_DETAIL_JSON:?missing PR_DETAIL_JSON}" ;;
  *"pr edit"*) printf 'edited\n' ;;
  *"pr merge"*) printf 'merged\n' ;;
  *) printf '{}\n' ;;
esac
exit 0
EOF
chmod +x "$TMP/gh-stub.sh"
export GH_STUB_LOG="$TMP/gh-stub.log"
write_detail() { # <head>
  cat >"$TMP/detail.json" <<EOF
{"number":7,"title":"e7 fixture","body":"- Builder: dsh / orchestrator / prov/build-model\n\n## Agents & models\n\n- Builder: dsh / orchestrator / prov/build-model\n- Role: build\n- Reviewer: none yet\n- Ticket: t-e7\n","headRefName":"opencode/t-e7","headRefOid":"$1","baseRefName":"main","baseRefOid":"dddddddddddddddddddddddddddddddddddddddd","statusCheckRollup":[]}
EOF
  export PR_DETAIL_JSON="$TMP/detail.json"
}
run_merge() {
  : >"$GH_STUB_LOG"
  local _rc=0
  ROLE_SCOPE_ALLOW_TESTS=1 OPENCODE_EXEC_STATE="$ESTATE" GH_AGENT="$TMP/gh-stub.sh" \
    bash "$ROOT/scripts/pr-merge.sh" "$_REPO" 7 >"$TMP/merge.out" 2>"$TMP/merge.err" || _rc=$?
  merge_rc="$_rc"
}
merged() { grep -qF "pr merge 7" "$GH_STUB_LOG"; }

seed_e7 pass "$_HEAD"; write_detail "$_HEAD"; run_merge
eq "e7-allow-verify-pass-no-ci-no-ruleset-rc0" "$merge_rc" "0"
if merged && grep -qF -- "--match-head-commit $_HEAD" "$GH_STUB_LOG"; then ok "e7-allow-merge-called-at-head"; else bad "e7-allow-merge-called-at-head"; cat "$GH_STUB_LOG"; cat "$TMP/merge.err"; fi

seed_e7 fail "$_HEAD"; write_detail "$_HEAD"; run_merge
if [ "$merge_rc" != "0" ] && ! merged; then ok "e7-refuse-verify-fail"; else bad "e7-refuse-verify-fail (rc=$merge_rc)"; cat "$TMP/merge.err"; fi

seed_e7 pass "$_HEAD2"; write_detail "$_HEAD"; run_merge
if [ "$merge_rc" != "0" ] && ! merged; then ok "e7-refuse-stale-head-verify"; else bad "e7-refuse-stale-head-verify (rc=$merge_rc)"; cat "$TMP/merge.err"; fi

seed_e7 pass "$_HEAD"; rm -f "$ESTATE/verify-outcomes.tsv"; write_detail "$_HEAD"; run_merge
if [ "$merge_rc" != "0" ] && ! merged; then ok "e7-refuse-verify-absent"; else bad "e7-refuse-verify-absent (rc=$merge_rc)"; cat "$TMP/merge.err"; fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
