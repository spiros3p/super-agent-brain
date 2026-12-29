#!/usr/bin/env bash
# demo.sh - deterministic offline two-repo demo driver.
# Copies examples/demo-platform fixtures into a temp workspace, runs the
# init/intake/preflight/dispatch/critic/site-build loop with real scripts,
# then cleans up. No network, no keys, no model calls. Step 4 (DISPATCH)
# is the only stubbed step and is labelled STUB.
# Usage: demo.sh [--keep-workdir]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURES="$ROOT/examples/demo-platform"

KEEP_WORKDIR=0
for arg in "$@"; do
  case "$arg" in
    --keep-workdir) KEEP_WORKDIR=1 ;;
    *) echo "[demo] FAIL: unknown arg: $arg" >&2; echo "Usage: demo.sh [--keep-workdir]" >&2; exit 2 ;;
  esac
done

START_EPOCH="$(date +%s)"
WORKDIR="$(mktemp -d /tmp/demo-workdir.XXXXXX)"
cleanup() {
  if [ "$KEEP_WORKDIR" -eq 0 ]; then
    rm -rf "$WORKDIR"
  else
    echo "[demo] workdir kept: $WORKDIR"
  fi
}
trap cleanup EXIT INT TERM

export PYTHONDONTWRITEBYTECODE=1
export GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@example.invalid
export GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@example.invalid

WS="$WORKDIR/ws"
mkdir -p "$WS"

fail() { echo "[demo] FAIL: $*" >&2; exit 1; }

# --- Step 1: INIT (REAL) -------------------------------------------------
echo "[demo] step 1/7 INIT (REAL)"
for repo in cli site; do
  cp -R "$FIXTURES/$repo" "$WS/$repo"
  git -c init.defaultBranch=main init -q "$WS/$repo"
  git -C "$WS/$repo" add -A
  git -C "$WS/$repo" commit -q -m "demo: initial fixture import"
done
bash "$ROOT/scripts/init.sh" --dir "$WS"
[ -f "$WS/scripts/workspace.conf" ] || fail "step 1: workspace.conf not written"
echo "[demo] step 1 PASS: workspace.conf written"

# --- Step 2: INTAKE (REAL) -----------------------------------------------
echo "[demo] step 2/7 INTAKE (REAL)"
BRIEF="$WORKDIR/brief.txt"
cat >"$BRIEF" <<'EOF'
Ticket: fix planted off-by-one bug in cli count_lines
Repo: cli
Task: count_lines in cli.py subtracts one from the real line count.
Fix that single line so the cli tests pass, with or without trailing newlines.
Verify: run the cli unittest suite in the cli repo with python3.
EOF
[ -s "$BRIEF" ] || fail "step 2: brief file empty"
echo "[demo] step 2 PASS: brief written to brief.txt"

# --- Step 3: PREFLIGHT (REAL) --------------------------------------------
echo "[demo] step 3/7 PREFLIGHT (REAL)"
bash "$ROOT/scripts/check-brief-secrets.sh" <"$BRIEF" \
  || fail "step 3: brief secrets check not clean"
RISK_OUT="$(bash "$ROOT/scripts/check-brief-risk.sh" <"$BRIEF")" \
  || fail "step 3: brief risk check failed"
printf '%s\n' "$RISK_OUT"
case "$RISK_OUT" in
  *"risk: LOW"*) ;;
  *) fail "step 3: brief risk is not LOW" ;;
esac
echo "[demo] step 3 PASS: brief clean, risk LOW"

# --- Step 4: DISPATCH (STUB) ---------------------------------------------
echo "[demo] step 4/7 DISPATCH (STUB)"
echo "[demo] STUB: driver inline edit stands in for a model executor"
run_cli_tests() { (cd "$WS/cli" && python3 -B -m unittest test_cli); }
if run_cli_tests >"$WORKDIR/pre-fix-tests.log" 2>&1; then
  cat "$WORKDIR/pre-fix-tests.log"
  fail "step 4: cli tests passed before fix (planted bug missing)"
else
  echo "[demo] pre-fix cli tests FAIL as expected (planted bug)"
fi
python3 - "$WS/cli/cli.py" <<'PY' || fail "step 4: stub fix did not apply exactly once"
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = "return len(text.splitlines()) - 1  # BUG: off-by-one, fix me"
new = "return len(text.splitlines())"
if text.count(old) != 1:
    raise SystemExit("planted bug line not found exactly once")
path.write_text(text.replace(old, new), encoding="utf-8")
print("[demo] STUB fix applied: count_lines off-by-one corrected (one line)")
PY
run_cli_tests >"$WORKDIR/post-fix-tests.log" 2>&1 \
  || { cat "$WORKDIR/post-fix-tests.log"; fail "step 4: cli tests still fail after fix"; }
cat "$WORKDIR/post-fix-tests.log"
echo "[demo] post-fix cli tests PASS"
echo "[demo] step 4 PASS (STUB)"

# --- Step 5: CRITIC (REAL git) -------------------------------------------
echo "[demo] step 5/7 CRITIC (REAL)"
DIFF_STAT="$(git -C "$WS/cli" diff HEAD --stat)"
[ -n "$DIFF_STAT" ] || fail "step 5: cli diff empty before commit"
printf '%s\n' "$DIFF_STAT"
git -C "$WS/cli" add cli.py
git -C "$WS/cli" commit -q -m "fix(cli): count lines correctly"
COMMIT_STAT="$(git -C "$WS/cli" show --stat --format='%h %s' HEAD)"
[ -n "$COMMIT_STAT" ] || fail "step 5: fix commit empty"
printf '%s\n' "$COMMIT_STAT"
# init.sh (step 1) scaffolds an untracked .opencode-scope.json in each
# child repo (S3; commit-to-base is the owner's later step) - exempt it.
STATUS_RAW=""; STATUS_RC=0
STATUS_RAW="$(git -C "$WS/cli" status --porcelain)" || STATUS_RC=$?
[ "$STATUS_RC" -eq 0 ] || fail "step 5: git status failed (exit $STATUS_RC)"
STATUS_OUT="$(printf '%s\n' "$STATUS_RAW" | grep -Fxv '?? .opencode-scope.json' || true)"
[ -z "$STATUS_OUT" ] || fail "step 5: cli tree not clean after commit: $STATUS_OUT"
echo "[demo] step 5 PASS: fix committed, cli tree clean"

# --- Step 6: SITE BUILD (REAL) -------------------------------------------
echo "[demo] step 6/7 SITE BUILD (REAL)"
python3 -B "$WS/site/build.py"
[ -f "$WS/site/dist/index.html" ] || fail "step 6: dist/index.html missing"
grep -qF "<title>Demo Site Home</title>" "$WS/site/dist/index.html" \
  || fail "step 6: dist/index.html missing page title"
[ -f "$WS/site/dist/about.html" ] || fail "step 6: dist/about.html missing"
[ -f "$WS/site/dist/guide.html" ] || fail "step 6: dist/guide.html missing"
echo "[demo] step 6 PASS: site built, page title present"

# --- Step 7: SUMMARY (REAL) ----------------------------------------------
echo "[demo] step 7/7 SUMMARY (REAL)"
ELAPSED=$(( $(date +%s) - START_EPOCH ))
echo "[demo] SUMMARY: 7/7 steps PASS elapsed=${ELAPSED}s"
echo "[demo] all steps PASS"
