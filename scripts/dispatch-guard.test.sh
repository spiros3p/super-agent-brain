#!/usr/bin/env bash
# Offline tests for scripts/dispatch-guard.sh. Builds a temp root with lane
# files, workspace.conf, two service main dirs, and a dispatch log. The root
# itself is a git repo (brain tickets use --dir root). No network, no runner.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$HERE/dispatch-guard.sh"

TMP="$(mktemp -d /tmp/dispatch-guard-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/opencode/models" "$TMP/.opencode-exec" "$TMP/scripts"
cat >"$TMP/opencode/models/build.json" <<'EOF'
{"agent": "build", "model": "opencode-go/muse-spark-1.3-contributor"}
EOF
cat >"$TMP/opencode/models/review.json" <<'EOF'
{"agent": "plan", "model": "opencode-go/claude-haiku-5-5", "variant": "high"}
EOF
cat >"$TMP/opencode/models/architect.json" <<'EOF'
{"agent": "build", "model": "opencode-go/gemini-4-argon", "variant": "high"}
EOF
cat >"$TMP/opencode/models/smoke.json" <<'EOF'
{"agent": "plan", "model": "opencode/deepseek-v4.1-flash-free", "variant": "high"}
EOF
cat >"$TMP/opencode/models/planning.json" <<'EOF'
{"agent": "plan", "model": "opencode-go/gemini-4-argon", "variant": "high"}
EOF
cat >"$TMP/opencode/models/architect-fallback.json" <<'EOF'
{"agent": "build", "model": "nvidia/moonshotai/kimi-k3.1-pro", "variant": "high"}
EOF
cat >"$TMP/opencode/models/designer.json" <<'EOF'
{"agent": "build", "model": "opencode-go/muse-spark-1.3-contributor", "variant": "high"}
EOF
cat >"$TMP/opencode/models/tester.json" <<'EOF'
{"agent": "build", "model": "opencode-go/muse-spark-1.3-contributor", "variant": "high"}
EOF
cat >"$TMP/opencode/models/designer-fallback.json" <<'EOF'
{"agent": "build", "model": "nvidia/stepfun-ai/step-5-preview", "variant": "high"}
EOF
cat >"$TMP/opencode/models/seo.json" <<'EOF'
{"agent": "build", "model": "opencode-go/deepseek-v4.1-flash", "variant": "high"}
EOF
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$TMP/.opencode-exec/dispatch-log.tsv"
printf '%s\t2026-11-20T00:00:00Z\tsmoke\tplan\topencode/deepseek-v4.1-flash-free\thigh\tsmoked-ticket\tbuild\t-\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-log.tsv"
printf '1\t2026-11-20T00:00:00Z\tsmoke\tplan\topencode/deepseek-v4.1-flash-free\thigh\tstale-smoke-ticket\tbuild\t-\n' >>"$TMP/.opencode-exec/dispatch-log.tsv"
# S2 per-run outcomes (dispatch-outcomes.tsv): rc=0 smoke rows unlock
# --batch; log rows above alone no longer do.
printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n' >"$TMP/.opencode-exec/dispatch-outcomes.tsv"
printf '%s\t2026-11-20T00:00:00Z\tsmoked-ticket\tsmoke\trepo\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
printf '1\t2026-11-20T00:00:00Z\tstale-smoke-ticket\tsmoke\trepo\t0\tabc123\n' >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
printf '%s\t2026-11-20T00:00:00Z\tfailed-smoke-ticket\tsmoke\trepo\t1\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
# Default quota snapshot (M1b): fresh below-warn so pre-existing cases run
# the quota path silent-green. Quota cases below use per-case fixtures via
# QUOTA_SNAPSHOT_FILE.
printf '# quota-snapshot\t1\n' >"$TMP/.opencode-exec/quota-snapshot.tsv"
printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n' >>"$TMP/.opencode-exec/quota-snapshot.tsv"
printf '%s\t2026-12-27T00:00:00Z\trolling\t10\t-\tok\n' "$(date +%s)" >>"$TMP/.opencode-exec/quota-snapshot.tsv"
# Default token-scope snapshot (G4): fresh PASS so pre-existing cases run
# the token path silent-green. Token cases below use per-case fixtures via
# TOKEN_SCOPE_SNAPSHOT_FILE.
printf '# token-scope\t1\n' >"$TMP/.opencode-exec/token-scope.tsv"
printf 'ts_epoch\tverdict\tkind\tbad_scopes\n' >>"$TMP/.opencode-exec/token-scope.tsv"
printf '%s\tPASS\tclassic\t-\n' "$(date +%s)" >>"$TMP/.opencode-exec/token-scope.tsv"

# Main-dir fixtures: workspace.conf + helper copy + two service main dirs.
cp "$HERE/main-dir.sh" "$TMP/scripts/main-dir.sh"
printf 'repo|git@example.com:org/repo.git\nsvc|git@example.com:org/svc.git\n' >"$TMP/scripts/workspace.conf"
mkdir -p "$TMP/repo" "$TMP/svc" "$TMP/other"
git init -q "$TMP/repo" 2>/dev/null || true
git init -q "$TMP/svc" 2>/dev/null || true
git init -q "$TMP/other" 2>/dev/null || true
for d in repo svc other; do
  git -C "$TMP/$d" config user.email "test@example.com"
  git -C "$TMP/$d" config user.name "test"
  git -C "$TMP/$d" config commit.gpgsign false
  printf 'x\n' >"$TMP/$d/file.txt"
  git -C "$TMP/$d" add -A
  git -C "$TMP/$d" commit -qm "init $d"
done
REPO="$TMP/repo"
SVC="$TMP/svc"
OTHER="$TMP/other"

# Platform root is a git repo; nested mains + err files + state are ignored
# (mirrors the production .gitignore) so the root stays clean.
printf '/repo/\n/svc/\n/other/\n*.err\n.opencode-exec/\n' >"$TMP/.gitignore"
git init -q "$TMP" 2>/dev/null || true
git -C "$TMP" config user.email "test@example.com"
git -C "$TMP" config user.name "test"
git -C "$TMP" config commit.gpgsign false
git -C "$TMP" add -A
git -C "$TMP" commit -qm "fixture" 2>/dev/null || true

export DISPATCH_GUARD_ROOT="$TMP"

PASS=0; FAIL_COUNT=0
expect_pass() { # <name> <args...>
  local name="$1"; shift
  if bash "$GUARD" "$@" >/dev/null 2>"$TMP/$name.err"; then
    echo "ok: $name (pass as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $name should PASS but failed:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
expect_fail() { # <name> [pattern] <args...>
  local name="$1" pat="$2"; shift 2
  if bash "$GUARD" "$@" >/dev/null 2>"$TMP/$name.err"; then
    echo "NOT OK: $name should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
  else
    if [ -n "$pat" ] && ! grep -qF -- "$pat" "$TMP/$name.err"; then
      echo "NOT OK: $name should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
    else
      echo "ok: $name (failed as expected)"; PASS=$((PASS+1))
    fi
  fi
}

# 1. local build pass on a service main dir
expect_pass "local-build" --lane build --ticket abc-123 --task-class build --dir "$REPO"
# 2. unknown lane fails
expect_fail "unknown-lane" "unknown lane" --lane nope --ticket abc-123 --task-class build --dir "$REPO"
# 3. lane-derived model: --model override rejected
expect_fail "model-override" "--model override" --lane build --ticket abc-123 --task-class build --dir "$REPO" --model opencode-go/muse-spark-1.3-contributor
# 4. lane-derived agent: --agent override rejected
expect_fail "agent-override" "--agent override" --lane build --ticket abc-123 --task-class build --dir "$REPO" --agent build
# 5. review lane without review class fails
expect_fail "review-lane-class" "without --task-class review" --lane review --ticket abc-123 --task-class build --dir "$REPO"
# 6. review class on build lane fails
expect_fail "review-class-lane" "non-review lane" --lane build --ticket abc-123 --task-class review --dir "$REPO"
# 7. review lane + review class passes
expect_pass "review-ok" --lane review --ticket abc-123 --task-class review --dir "$REPO"
# designer/tester exclusive lane-class gates both directions
expect_pass "designer-ok" --lane designer --ticket abc-123 --task-class design --dir "$REPO"
expect_fail "designer-needs-design-class" "designer lane without --task-class design" --lane designer --ticket abc-123 --task-class build --dir "$REPO"
expect_fail "design-class-needs-designer-lane" "non-designer lane" --lane build --ticket abc-123 --task-class design --dir "$REPO"
expect_pass "tester-ok" --lane tester --ticket abc-123 --task-class test --dir "$REPO"
expect_fail "tester-needs-test-class" "tester lane without --task-class test" --lane tester --ticket abc-123 --task-class build --dir "$REPO"
expect_fail "test-class-needs-tester-lane" "non-tester lane" --lane build --ticket abc-123 --task-class test --dir "$REPO"
expect_fail "remote-designer-local-only" "refusing remote designer" --lane designer --ticket abc-123 --task-class design --remote --repo acme/app --model opencode-go/muse-spark-1.3-contributor
expect_fail "remote-tester-local-only" "refusing remote tester" --lane tester --ticket abc-123 --task-class test --remote --repo acme/app --model opencode-go/muse-spark-1.3-contributor
expect_fail "remote-seo-local-only" "refusing remote seo" --lane seo --ticket abc-123 --task-class build --remote --repo acme/app --model opencode-go/deepseek-v4.1-flash
# 8. architect without reason fails
expect_fail "architect-no-reason" "without --architect-reason" --lane architect --ticket abc-123 --task-class architecture --dir "$REPO"
# 9. architect with reason passes
expect_pass "architect-ok" --lane architect --ticket abc-123 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
# 10. reason on non-flagship fails
expect_fail "reason-nonflagship" "non-flagship" --lane build --ticket abc-123 --task-class build --dir "$REPO" --architect-reason "x"
# 10b. architect-fallback lane also requires a reason regardless of model.
expect_fail "architect-fallback-no-reason" "without --architect-reason" --lane architect-fallback --ticket abc-123 --task-class architecture --dir "$REPO"
expect_pass "architect-fallback-ok" --lane architect-fallback --ticket abc-123 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
# 11. planning (gemini) without reason fails
expect_fail "planning-no-reason" "without --architect-reason" --lane planning --ticket abc-123 --task-class planning --dir "$REPO"
# 12. remote review forbidden
expect_fail "remote-review" "refusing remote review dispatch" --lane review --ticket abc-123 --task-class review --remote --repo acme/app --model opencode-go/claude-haiku-5-5
# 13. remote with --worktree fails (flag removed by ADR-009)
expect_fail "remote-worktree-removed" "removed by ADR-009" --lane build --ticket abc-123 --task-class build --remote --repo acme/app --worktree --model opencode-go/muse-spark-1.3-contributor
# 14. remote without repo fails
expect_fail "remote-no-repo" "--repo" --lane build --ticket abc-123 --task-class build --remote --model opencode-go/muse-spark-1.3-contributor
# 15. remote with dir fails
expect_fail "remote-with-dir" "no local dir" --lane build --ticket abc-123 --task-class build --remote --repo acme/app --model opencode-go/muse-spark-1.3-contributor --dir "$REPO"
# 16. remote build with exact lane model passes (narrow exception, no worktree flag)
expect_pass "remote-ok" --lane build --ticket abc-123 --task-class build --remote --repo acme/app --model opencode-go/muse-spark-1.3-contributor
# 17. batch without smoke outcome row fails (message says rerun smoke)
expect_fail "batch-no-smoke" "rerun smoke" --lane build --ticket fresh-1 --task-class build --dir "$REPO" --batch
grep -qF "no recent (24h) smoke row" "$TMP/batch-no-smoke.err" || { echo "NOT OK: batch-no-smoke message misses smoke-row phrase:"; cat "$TMP/batch-no-smoke.err"; FAIL_COUNT=$((FAIL_COUNT+1)); }
# 18. batch with rc=0 smoke OUTCOME row passes
expect_pass "batch-ok" --lane build --ticket smoked-ticket --task-class build --dir "$REPO" --batch
# 18b. batch with only an rc=1 smoke outcome row fails (S2)
expect_fail "batch-failed-smoke-outcome" "rerun smoke" --lane build --ticket failed-smoke-ticket --task-class build --dir "$REPO" --batch
# 18c. batch with only a dispatch-LOG smoke row (no outcome) fails (S2,
# fail-closed: pre-S2 smoke must rerun). fresh-1 has neither; give it a
# log-only row here (ticket+repo stamped in the log) and still refuse.
printf '%s\t2026-11-20T00:00:00Z\tsmoke\tplan\topencode/deepseek-v4.1-flash-free\thigh\tlogonly-ticket\tbuild\t-\trepo\t%s/repo\n' "$(date +%s)" "$TMP" >>"$TMP/.opencode-exec/dispatch-log.tsv"
expect_fail "batch-logonly-smoke-refused" "rerun smoke" --lane build --ticket logonly-ticket --task-class build --dir "$REPO" --batch
# 19. batch on smoke lane fails
expect_fail "batch-on-smoke" "--batch on smoke" --lane smoke --ticket smoked-ticket --task-class build --dir "$REPO" --batch
# 19b. batch with only a stale (>24h) smoke outcome row fails
expect_fail "batch-stale-smoke" "no recent (24h) smoke row" --lane build --ticket stale-smoke-ticket --task-class build --dir "$REPO" --batch
# 19c. smoke outcome bound to ANOTHER repo (col 5) does not admit this
# repo; matching repo admits; an outcome with empty repo admits by
# ticket+recency (analogous legacy rule).
printf '%s\t2026-11-20T00:00:00Z\tcrossrepo-ticket\tsmoke\tsvc\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
expect_fail "batch-crossrepo-smoke-refused" "no recent (24h) smoke row" --lane build --ticket crossrepo-ticket --task-class build --dir "$REPO" --batch
expect_pass "batch-crossrepo-own-repo-ok" --lane build --ticket crossrepo-ticket --task-class build --dir "$TMP/svc" --batch
printf '%s\t2026-11-20T00:00:00Z\tlegacy9-ticket\tsmoke\t\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
expect_pass "batch-legacy-emptyrepo-outcome-ok" --lane build --ticket legacy9-ticket --task-class build --dir "$REPO" --batch
# 19d. Remote --batch: owner/repo resolves to the workspace dir slug stamped
# by local smoke outcomes (conf: repo|...:org/repo.git). Matching slug
# admits, another repo's slug refuses.
printf '%s\t2026-11-20T00:00:00Z\trsmoke1\tsmoke\trepo\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
expect_pass "batch-remote-smoke-ok" --lane build --ticket rsmoke1 --task-class build --remote --repo org/repo --model opencode-go/muse-spark-1.3-contributor --batch
printf '%s\t2026-11-20T00:00:00Z\trsmoke2\tsmoke\tsvc\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
expect_fail "batch-remote-crossrepo-refused" "no recent (24h) smoke row" --lane build --ticket rsmoke2 --task-class build --remote --repo org/repo --model opencode-go/muse-spark-1.3-contributor --batch
# 19e. Unresolvable remote repo (not in workspace.conf): another repo's
# stamped outcome must NOT admit it (fail closed); an unstamped outcome
# (empty repo) does.
printf '%s\t2026-11-20T00:00:00Z\trsmoke3\tsmoke\tsvc\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
expect_fail "batch-remote-unresolved-stamped-refused" "no recent (24h) smoke row" --lane build --ticket rsmoke3 --task-class build --remote --repo org/notinconf --model opencode-go/muse-spark-1.3-contributor --batch
printf '%s\t2026-11-20T00:00:00Z\trsmoke4\tsmoke\t\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/dispatch-outcomes.tsv"
expect_pass "batch-remote-unresolved-legacy-ok" --lane build --ticket rsmoke4 --task-class build --remote --repo org/notinconf --model opencode-go/muse-spark-1.3-contributor --batch
# 19f. OPENCODE_EXEC_STATE state-dir rule: --batch reads the smoke
# outcomes from the alt state (ticket exists only there).
# Alt state lives under the gitignored .opencode-exec/ so the platform-root
# dirty-tree checks below stay clean.
mkdir -p "$TMP/.opencode-exec/alt-state"
printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n' >"$TMP/.opencode-exec/alt-state/dispatch-outcomes.tsv"
printf '%s\t2026-11-20T00:00:00Z\talt-smoke-ticket\tsmoke\trepo\t0\tabc123\n' "$(date +%s)" >>"$TMP/.opencode-exec/alt-state/dispatch-outcomes.tsv"
if OPENCODE_EXEC_STATE="$TMP/.opencode-exec/alt-state" bash "$GUARD" --lane build --ticket alt-smoke-ticket --task-class build --dir "$REPO" --batch >/dev/null 2>"$TMP/batch-alt-state.err"; then
  echo "ok: batch-alt-state-ok"; PASS=$((PASS+1))
else
  echo "NOT OK: batch-alt-state should PASS via OPENCODE_EXEC_STATE outcomes:"; cat "$TMP/batch-alt-state.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# 19g. Log-only smoke in a rotated generation (B8 .1.gz) no longer
# admits --batch (S2): no outcomes file -> refused, rerun smoke.
mkdir -p "$TMP/.opencode-exec/alt-state-rot"
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$TMP/.opencode-exec/alt-state-rot/dispatch-log.tsv"
{
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n'
  printf '%s\t2026-11-20T00:00:00Z\tsmoke\tplan\topencode/deepseek-v4.1-flash-free\thigh\trot-smoke-ticket\tbuild\t-\n' "$(date +%s)"
} | gzip >"$TMP/.opencode-exec/alt-state-rot/dispatch-log.tsv.1.gz"
if OPENCODE_EXEC_STATE="$TMP/.opencode-exec/alt-state-rot" bash "$GUARD" --lane build --ticket rot-smoke-ticket --task-class build --dir "$REPO" --batch >/dev/null 2>"$TMP/batch-rot-state.err"; then
  echo "NOT OK: batch-rotated-logonly-smoke should be REFUSED (S2):"; FAIL_COUNT=$((FAIL_COUNT+1))
elif grep -qF "rerun smoke" "$TMP/batch-rot-state.err"; then
  echo "ok: batch-rotated-logonly-smoke-refused-s2"; PASS=$((PASS+1))
else
  echo "NOT OK: batch-rotated-logonly refusal misses rerun-smoke:"; cat "$TMP/batch-rot-state.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# 20. local dir outside the root fails
expect_fail "dir-outside" "main checkout" --lane build --ticket abc-123 --task-class build --dir /tmp
# 21. platform root passes (brain tickets run at the root)
expect_pass "dir-platform-root" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
# 22. inside-root dir not in workspace.conf fails
expect_fail "dir-not-a-main" "main checkout" --lane build --ticket abc-123 --task-class build --dir "$OTHER"
# 23. remote with exact lane model passes (narrow exception)
expect_pass "remote-model-equal" --lane build --ticket abc-123 --task-class build --remote --repo acme/app --model opencode-go/muse-spark-1.3-contributor
# 24. remote with mismatched model fails
expect_fail "remote-model-mismatch" "mismatch" --lane build --ticket abc-123 --task-class build --remote --repo acme/app --model opencode-go/deepseek-v4.1-flash
# 25. remote without model fails
expect_fail "remote-model-missing" "needs --model" --lane build --ticket abc-123 --task-class build --remote --repo acme/app
# 26. release ticket with dots passes (release-guard mandates release-<slug>-vX.Y.Z)
expect_pass "ticket-release-dots" --lane build --ticket release-app-admin-v0.16.0 --task-class config --dir "$REPO"
# 27. leading dot ticket fails
expect_fail "ticket-leading-dot" "dots allowed for versions" --lane build --ticket .release-foo --task-class build --dir "$REPO"
# 28. uppercase ticket fails
expect_fail "ticket-uppercase" "dots allowed for versions" --lane build --ticket Release-foo --task-class build --dir "$REPO"
# 29. slash ticket fails
expect_fail "ticket-slash" "dots allowed for versions" --lane build --ticket a/b --task-class build --dir "$REPO"
# 30. double-dot ticket fails (git-safe: no empty segments)
expect_fail "ticket-double-dot" "dots allowed for versions" --lane build --ticket a..b --task-class build --dir "$REPO"
# 31. trailing dot fails
expect_fail "ticket-trailing-dot" "dots allowed for versions" --lane build --ticket abc. --task-class build --dir "$REPO"
# 32. empty ticket fails (missing --ticket)
expect_fail "ticket-empty" "--ticket is required" --lane build --task-class build --dir "$REPO"
# 33. space in ticket fails
expect_fail "ticket-space" "dots allowed for versions" --lane build --ticket "a b" --task-class build --dir "$REPO"
# 34. leading hyphen fails
expect_fail "ticket-leading-hyphen" "dots allowed for versions" --lane build --ticket "-foo" --task-class build --dir "$REPO"
# 35. newline in ticket fails
expect_fail "ticket-newline" "dots allowed for versions" --lane build --ticket "$(printf 'a\nb')" --task-class build --dir "$REPO"
# 36. local --worktree flag fails (removed by ADR-009)
expect_fail "local-worktree-removed" "removed by ADR-009" --lane build --ticket abc-123 --task-class build --dir "$REPO" --worktree
# 37. dirty main dir fails
printf 'dirty\n' >>"$REPO/file.txt"
expect_fail "dirty-main-dir" "dirty tree" --lane build --ticket abc-123 --task-class build --dir "$REPO"
git -C "$REPO" checkout -q -- file.txt
expect_pass "clean-main-dir-again" --lane build --ticket abc-123 --task-class build --dir "$REPO"
# 38. second service main dir passes
expect_pass "second-main-dir" --lane build --ticket abc-123 --task-class build --dir "$SVC"
# 39. dirty platform root fails (tracked brain file touched)
printf 'dirty\n' >>"$TMP/scripts/workspace.conf"
expect_fail "dirty-platform-root" "dirty tree" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
git -C "$TMP" checkout -q -- scripts/workspace.conf
expect_pass "clean-platform-root-again" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
# 40. dirty ATTENTION.md at the platform root does NOT block (live
# orchestrator operational state); same for RISK-LOG.md.
printf 'note\n' >"$TMP/ATTENTION.md"
git -C "$TMP" add ATTENTION.md
git -C "$TMP" commit -qm "attention fixture" 2>/dev/null || true
printf 'dirty\n' >>"$TMP/ATTENTION.md"
expect_pass "dirty-attention-root-ok" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
git -C "$TMP" checkout -q -- ATTENTION.md
printf 'log\n' >"$TMP/RISK-LOG.md"
git -C "$TMP" add RISK-LOG.md
git -C "$TMP" commit -qm "risklog fixture" 2>/dev/null || true
printf 'dirty\n' >>"$TMP/RISK-LOG.md"
expect_pass "dirty-risklog-root-ok" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
git -C "$TMP" checkout -q -- RISK-LOG.md
# 41. ATTENTION.md dirt does not mask real dirt at the platform root.
printf 'dirty\n' >>"$TMP/ATTENTION.md"
printf 'dirty\n' >>"$TMP/scripts/workspace.conf"
expect_fail "dirty-attention-plus-real" "dirty tree" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
git -C "$TMP" checkout -q -- ATTENTION.md scripts/workspace.conf
expect_pass "clean-platform-root-final" --lane build --ticket abc-123 --task-class platform --dir "$TMP"
# 42. dirty ATTENTION.md in a child repo still fails (strict).
printf 'note\n' >"$REPO/ATTENTION.md"
git -C "$REPO" add ATTENTION.md
git -C "$REPO" commit -qm "attention fixture" 2>/dev/null || true
printf 'dirty\n' >>"$REPO/ATTENTION.md"
expect_fail "dirty-attention-child" "dirty tree" --lane build --ticket abc-123 --task-class build --dir "$REPO"
git -C "$REPO" checkout -q -- ATTENTION.md

# 42b. E1 fail-closed git status: a shimmed `git status` exiting 128 must
# refuse naming the git-status failure (never read as a clean tree), and a
# registered non-checkout dir refuses before dispatch too.
REAL_GIT="$(command -v git)"
mkdir -p "$TMP/fakebin"
cat >"$TMP/fakebin/git" <<FAKEGIT
#!/usr/bin/env bash
case "\$*" in
  *"status --porcelain"*) echo "fake-git: status broken" >&2; exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
FAKEGIT
chmod +x "$TMP/fakebin/git"
if PATH="$TMP/fakebin:$PATH" bash "$GUARD" --lane build --ticket abc-123 --task-class build --dir "$REPO" >/dev/null 2>"$TMP/git-status-fail.err"; then
  echo "NOT OK: git-status-failure should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
elif grep -qF "git status failed" "$TMP/git-status-fail.err" && grep -qF "refusing to treat tree as clean" "$TMP/git-status-fail.err" \
    && ! grep -qF "dispatch-guard: PASS" "$TMP/git-status-fail.err"; then
  echo "ok: git-status-failure-refused-named"; PASS=$((PASS+1))
else
  echo "NOT OK: git-status-failure wrong stderr:"; cat "$TMP/git-status-fail.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# Non-checkout fixture: a standalone root (not itself a git repo) with a
# registered service dir that is not a checkout. (A subdir of $TMP would
# still resolve inside the fixture root repo, so it cannot stand in.)
NG="$(mktemp -d /tmp/dispatch-guard-notgit.XXXXXX)"
mkdir -p "$NG/scripts" "$NG/opencode/models" "$NG/svcx"
cp "$TMP/opencode/models/build.json" "$NG/opencode/models/build.json"
cp "$HERE/main-dir.sh" "$NG/scripts/main-dir.sh"
printf 'svcx|git@example.com:org/svcx.git\n' >"$NG/scripts/workspace.conf"
if DISPATCH_GUARD_ROOT="$NG" bash "$GUARD" --lane build --ticket abc-123 --task-class build --dir "$NG/svcx" >/dev/null 2>"$TMP/non-checkout.err"; then
  echo "NOT OK: non-checkout dir should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
elif grep -qF "not a git checkout" "$TMP/non-checkout.err"; then
  echo "ok: non-checkout-dir-refused"; PASS=$((PASS+1))
else
  echo "NOT OK: non-checkout dir wrong stderr:"; cat "$TMP/non-checkout.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
rm -rf "$NG"
# Exemption still applies on SUCCESSFUL status (case 40 passes above);
# a failed status at the platform root also refuses by name.
if PATH="$TMP/fakebin:$PATH" bash "$GUARD" --lane build --ticket abc-123 --task-class platform --dir "$TMP" >/dev/null 2>"$TMP/git-status-fail-root.err"; then
  echo "NOT OK: platform-root git-status-failure should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
elif grep -qF "git status failed" "$TMP/git-status-fail-root.err"; then
  echo "ok: platform-root-git-status-failure-refused"; PASS=$((PASS+1))
else
  echo "NOT OK: platform-root git-status-failure wrong stderr:"; cat "$TMP/git-status-fail-root.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 43. large-diff sanity: plain unrelated-history sanity check at the hard-coded
# 3000-line threshold (not a wrong-base guard). Back REPO by a local bare
# origin so refs/remotes/origin/main resolves offline. Oversized branch is
# refused; --allow-large-diff permits it; small diff passes.
git init -q --bare "$TMP/origin-repo.git" 2>/dev/null || true
git -C "$REPO" branch -M main 2>/dev/null || true
git -C "$REPO" remote add origin "$TMP/origin-repo.git" 2>/dev/null || true
git -C "$REPO" push -q -u origin main 2>/dev/null || true
git -C "$REPO" remote set-head origin -a >/dev/null 2>&1 || true
git -C "$REPO" checkout -qb opencode/big-diff 2>/dev/null || git -C "$REPO" checkout -q opencode/big-diff
python3 -c "print('\n'.join('line %d' % i for i in range(3500)))" >"$REPO/big.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -qm "big diff" 2>/dev/null || true
git -C "$REPO" checkout -q main
expect_fail "large-diff-refused" "changed lines" --lane build --ticket big-diff --task-class build --dir "$REPO"
if grep -qF -- "file changed" "$TMP/large-diff-refused.err"; then
  echo "ok: large-diff-shortstat"; PASS=$((PASS+1))
else
  echo "NOT OK: large-diff failure misses shortstat:"; cat "$TMP/large-diff-refused.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
if grep -qF -- "(max 3000)" "$TMP/large-diff-refused.err"; then
  echo "ok: large-diff-hardcoded-3000"; PASS=$((PASS+1))
else
  echo "NOT OK: large-diff max not hard-coded 3000:"; cat "$TMP/large-diff-refused.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
expect_pass "large-diff-allowed" --lane build --ticket big-diff --task-class build --dir "$REPO" --allow-large-diff
# env override deleted: a huge DISPATCH_GUARD_MAX_DIFF_LINES must not disable
# the guard (old bug: integer overflow in [ -gt ] let a 7000-line diff pass).
DISPATCH_GUARD_MAX_DIFF_LINES=99999999999999999999 bash "$GUARD" --lane build --ticket big-diff --task-class build --dir "$REPO" >/dev/null 2>"$TMP/large-diff-env-ignored.err" \
  && { echo "NOT OK: env override disabled the guard"; cat "$TMP/large-diff-env-ignored.err"; FAIL_COUNT=$((FAIL_COUNT+1)); } \
  || { echo "ok: large-diff-env-ignored"; PASS=$((PASS+1)); }
if grep -qF -- "DISPATCH_GUARD_MAX_DIFF_LINES" "$HERE/dispatch-guard.sh"; then
  echo "NOT OK: dispatch-guard.sh still references env override"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: no-env-override-in-guard"; PASS=$((PASS+1))
fi
# small diff under the threshold still passes without the flag.
git -C "$REPO" checkout -qb opencode/small-diff 2>/dev/null || git -C "$REPO" checkout -q opencode/small-diff
git -C "$REPO" checkout -q main -- big.txt 2>/dev/null || rm -f "$REPO/big.txt"
printf 'one\ntwo\n' >"$REPO/small.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -qm "small diff" 2>/dev/null || true
git -C "$REPO" checkout -q main
bash "$GUARD" --lane build --ticket small-diff --task-class build --dir "$REPO" >/dev/null 2>"$TMP/small-diff.err" \
  && { echo "ok: small-diff-pass"; PASS=$((PASS+1)); } \
  || { echo "NOT OK: small-diff should PASS:"; cat "$TMP/small-diff.err"; FAIL_COUNT=$((FAIL_COUNT+1)); }
git -C "$REPO" checkout -q main 2>/dev/null || true
git -C "$REPO" branch -D opencode/big-diff >/dev/null 2>&1 || true
git -C "$REPO" branch -D opencode/small-diff >/dev/null 2>&1 || true

# 44. orphan branch (no merge base) is refused fail-closed: without the
# merge-base check the three-dot diff errors (no merge base), the guard
# hides it via 2>/dev/null, counts 0 lines and PASSES.
git -C "$REPO" checkout -q --orphan opencode/orphan-big 2>/dev/null || git -C "$REPO" checkout --orphan opencode/orphan-big
git -C "$REPO" rm -q -rf . 2>/dev/null || true
python3 -c "print('\n'.join('line %d' % i for i in range(5000)))" >"$REPO/orphan.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -qm "orphan big" 2>/dev/null || true
git -C "$REPO" checkout -q main
expect_fail "orphan-no-merge-base" "no merge base" --lane build --ticket orphan-big --task-class build --dir "$REPO"
git -C "$REPO" checkout -q main 2>/dev/null || true
git -C "$REPO" branch -D opencode/orphan-big >/dev/null 2>&1 || true

# 45. stray LOCAL branch named origin/main must not shadow the
# remote-tracking ref: the guard diffs refs/remotes/origin/main, so a stray
# refs/heads/origin/main pointing at the ticket tip still refuses. A bare
# origin/main three-dot diff resolves to the stray branch (ambiguous
# warning), counts 0 and passes.
git -C "$REPO" checkout -qb opencode/stray-big 2>/dev/null || git -C "$REPO" checkout -q opencode/stray-big
python3 -c "print('\n'.join('line %d' % i for i in range(3500)))" >"$REPO/stray.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -qm "stray big" 2>/dev/null || true
git -C "$REPO" checkout -q main
git -C "$REPO" branch -D "origin/main" >/dev/null 2>&1 || true
git -C "$REPO" branch "origin/main" "opencode/stray-big" >/dev/null 2>&1 || true
expect_fail "stray-local-branch-refused" "changed lines" --lane build --ticket stray-big --task-class build --dir "$REPO"
git -C "$REPO" checkout -q main 2>/dev/null || true
git -C "$REPO" branch -D "origin/main" >/dev/null 2>&1 || true
git -C "$REPO" branch -D opencode/stray-big >/dev/null 2>&1 || true

# 46. count printing must not use print t+0 (counts above 2^31 print as
# 2e+10, which the non-digit fallback then treats as 0 - fail-open).
if grep -qF -- "print t+0" "$HERE/dispatch-guard.sh"; then
  echo "NOT OK: guard still uses print t+0 (scientific fail-open)"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: no-print-t-plus-zero"; PASS=$((PASS+1))
fi
if grep -qF -- 'printf "%.0f"' "$HERE/dispatch-guard.sh"; then
  echo "ok: printf-plain-count"; PASS=$((PASS+1))
else
  echo "NOT OK: guard misses printf plain count"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 47. custom provider via workspace.conf ALLOWED_PROVIDERS.
cat >"$TMP/opencode/models/custom-lane.json" <<'EOF'
{"agent":"build","model":"acme/m1","variant":"high"}
EOF
printf '# ALLOWED_PROVIDERS=acme\n' >>"$TMP/scripts/workspace.conf"
expect_pass "custom-provider-allowed" --lane custom-lane --ticket abc-123 --task-class build --dir "$REPO"
printf 'repo|git@example.com:org/repo.git\nsvc|git@example.com:org/svc.git\n' >"$TMP/scripts/workspace.conf"
expect_fail "custom-provider-unlisted" "unsupported model provider" --lane custom-lane --ticket abc-123 --task-class build --dir "$REPO"
rm -f "$TMP/opencode/models/custom-lane.json"

# 48. --owner-confirmation shape check (audit-p0 G5): well-formed
# GitHub references accepted offline (existence unverified here);
# free text and malformed references refused exit 64; empty rejected.
# (Verification of existence lives in the executors; the guard only
# checks the shape, with no network call.)
expect_pass "owner-confirmation-ok" --lane build --ticket abc-123 --task-class build --dir "$REPO" --owner-confirmation "org/repo#123"
expect_pass "owner-confirmation-url-ok" --lane build --ticket abc-123 --task-class build --dir "$REPO" --owner-confirmation "https://github.com/org/repo/pull/7#issuecomment-99"
expect_fail "owner-confirmation-freetext-refused" "free text refused" --lane build --ticket abc-123 --task-class build --dir "$REPO" --owner-confirmation "owner approved in chat"
expect_fail "owner-confirmation-badurl-refused" "must be a verified GitHub reference" --lane build --ticket abc-123 --task-class build --dir "$REPO" --owner-confirmation "https://github.com/org/repo/issues/7"
oc_rc=0
bash "$GUARD" --lane build --ticket abc-123 --task-class build --dir "$REPO" --owner-confirmation "" >/dev/null 2>"$TMP/owner-confirmation-empty.err" || oc_rc=$?
if [ "$oc_rc" -eq 64 ] && grep -qF -- "--owner-confirmation needs a non-empty value" "$TMP/owner-confirmation-empty.err"; then
  echo "ok: owner-confirmation-empty-exit-64"; PASS=$((PASS+1))
else
  echo "NOT OK: owner-confirmation empty want exit 64 + non-empty-value message, got rc=$oc_rc:"; cat "$TMP/owner-confirmation-empty.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 49. quota snapshot enforcement (M1b): per-case snapshot fixtures via
# QUOTA_SNAPSHOT_FILE; switch log is <snapshot-dir>/quota-switch.tsv.
mk_quota_snap() { # <dir> <ts_epoch> <percent>
  mkdir -p "$1"
  { printf '# quota-snapshot\t1\n'
    printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
    printf '%s\t2026-12-27T00:00:00Z\trolling\t%s\t-\tok\n' "$2" "$3"
  } >"$1/quota-snapshot.tsv"
}
run_quota_guard() { # <snap-file> <name> <guard args...>
  QSNAP="$1"; QNAME="$2"; shift 2
  QRC=0
  QUOTA_SNAPSHOT_FILE="$QSNAP" bash "$GUARD" "$@" >"$TMP/$QNAME.out" 2>"$TMP/$QNAME.err" || QRC=$?
}
q_rc() { # <label> <want-rc>
  if [ "$QRC" = "$2" ]; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 want rc=$2 got rc=$QRC err:"; cat "$TMP/$QNAME.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
q_has() { # <label> <needle> [file]
  local _f="${3:-$TMP/$QNAME.err}"
  if grep -qF -- "$2" "$_f"; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 missing '$2' in $_f:"; cat "$_f"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
q_reason() { # <label> <reason> <switch-file>
  if awk -F '\t' -v r="$2" '$7 == r { f = 1 } END { exit(f ? 0 : 1) }' "$3"; then
    echo "ok: $1"; PASS=$((PASS+1))
  else
    echo "NOT OK: $1 switch log missing reason=$2:"; cat "$3" 2>/dev/null || true; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
q_absent() { # <label> <path>
  if [ ! -e "$2" ]; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 should be absent: $2"; cat "$2"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
q_empty() { # <label> <file>
  if [ ! -s "$2" ]; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 should be empty:"; cat "$2"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
QD="$TMP/quota-cases"
mkdir -p "$QD"
QNOW="$(date +%s)"

# below-warn: silent pass, no switch log
mk_quota_snap "$QD/below" "$QNOW" 10
run_quota_guard "$QD/below/quota-snapshot.tsv" quota-below --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-below-warn-pass" 0
q_empty "quota-below-warn-silent" "$TMP/quota-below.err"
q_absent "quota-below-warn-no-switch" "$QD/below/quota-switch.tsv"

# build + warn: PASS + WARN stderr w/ max, no switch log
mk_quota_snap "$QD/build-warn" "$QNOW" 85
run_quota_guard "$QD/build-warn/quota-snapshot.tsv" quota-build-warn --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-build-warn-pass" 0
q_has "quota-build-warn-stderr" "WARN"
q_has "quota-build-warn-max" "85"
q_absent "quota-build-warn-no-switch" "$QD/build-warn/quota-switch.tsv"

# architect + warn: FAIL 64 + demote hint + switch row (warn-flagship)
mk_quota_snap "$QD/arch-warn" "$QNOW" 85
run_quota_guard "$QD/arch-warn/quota-snapshot.tsv" quota-arch-warn --lane architect --ticket quota-1 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
q_rc "quota-arch-warn-fail64" 64
q_has "quota-arch-warn-hint" "demote to architect-fallback (nvidia) or queue"
q_has "quota-arch-warn-max" "85"
q_has "quota-arch-warn-switch-header" "$(printf 'ts_epoch\tts_iso\tticket\tlane\tmodel\tmax_percent\treason')" "$QD/arch-warn/quota-switch.tsv"
q_reason "quota-arch-warn-switch-row" "warn-flagship" "$QD/arch-warn/quota-switch.tsv"
q_has "quota-arch-warn-switch-fields" "$(printf 'quota-1\tarchitect\topencode-go/gemini-4-argon\t85\twarn-flagship')" "$QD/arch-warn/quota-switch.tsv"

# build + crit: FAIL 64 w/ nvidia fallback hint + switch row (crit)
mk_quota_snap "$QD/build-crit" "$QNOW" 97
run_quota_guard "$QD/build-crit/quota-snapshot.tsv" quota-build-crit --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-build-crit-fail64" 64
q_has "quota-build-crit-hint" "demote to build-fallback (nvidia) or queue"
q_has "quota-build-crit-max" "97"
q_reason "quota-build-crit-switch-row" "crit" "$QD/build-crit/quota-switch.tsv"

# nvidia fallback lane + crit: PASS w/ quota note, no switch log
# (architect-fallback resolves to an nvidia/* model; flagship needs reason)
mk_quota_snap "$QD/nvidia-crit" "$QNOW" 97
run_quota_guard "$QD/nvidia-crit/quota-snapshot.tsv" quota-nvidia-crit --lane architect-fallback --ticket quota-1 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
q_rc "quota-nvidia-crit-pass" 0
q_has "quota-nvidia-crit-note" "nvidia"
q_has "quota-nvidia-crit-max" "97"
q_absent "quota-nvidia-crit-no-switch" "$QD/nvidia-crit/quota-switch.tsv"

# architect + stale: FAIL 64 stale/missing + refresh hint + switch row
mk_quota_snap "$QD/arch-stale" "$((QNOW - 7200))" 10
run_quota_guard "$QD/arch-stale/quota-snapshot.tsv" quota-arch-stale --lane architect --ticket quota-1 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
q_rc "quota-arch-stale-fail64" 64
q_has "quota-arch-stale-msg" "quota snapshot stale/missing; refresh: scripts/quota-meter.sh --snapshot $QD/arch-stale/quota-snapshot.tsv"
q_reason "quota-arch-stale-switch-row" "stale-flagship" "$QD/arch-stale/quota-switch.tsv"

# build + missing snapshot: PASS + WARN stderr, no switch log
mkdir -p "$QD/missing"
run_quota_guard "$QD/missing/quota-snapshot.tsv" quota-build-missing --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-build-missing-pass" 0
q_has "quota-build-missing-warn" "WARN"
q_has "quota-build-missing-stale" "quota snapshot stale/missing"
q_absent "quota-build-missing-no-switch" "$QD/missing/quota-switch.tsv"

# malformed snapshot (no parseable rows): flagship FAIL stale, standard PASS+WARN
mkdir -p "$QD/malformed"
{ printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf 'notanumber\t2026-12-27T00:00:00Z\trolling\tabc\t-\tok\n'
} >"$QD/malformed/quota-snapshot.tsv"
run_quota_guard "$QD/malformed/quota-snapshot.tsv" quota-arch-malformed --lane architect --ticket quota-1 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
q_rc "quota-arch-malformed-fail64" 64
q_has "quota-arch-malformed-msg" "quota snapshot stale/missing"
q_reason "quota-arch-malformed-switch-row" "stale-flagship" "$QD/malformed/quota-switch.tsv"
run_quota_guard "$QD/malformed/quota-snapshot.tsv" quota-build-malformed --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-build-malformed-pass" 0
q_has "quota-build-malformed-warn" "WARN"

# OPENCODE_EXEC_STATE resolution: no QUOTA_SNAPSHOT_FILE, empty alt state,
# flagship fails closed on the missing snapshot in the alt state dir.
mkdir -p "$QD/altstate"
QNAME="quota-altstate"; QRC=0
env -u QUOTA_SNAPSHOT_FILE OPENCODE_EXEC_STATE="$QD/altstate" bash "$GUARD" --lane architect --ticket quota-1 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X" >"$TMP/$QNAME.out" 2>"$TMP/$QNAME.err" || QRC=$?
q_rc "quota-altstate-stale-fail64" 64
q_has "quota-altstate-msg" "quota snapshot stale/missing; refresh: scripts/quota-meter.sh --snapshot $QD/altstate/quota-snapshot.tsv"

# switch log absent after an all-pass run (warn pass + below-warn pass)
mk_quota_snap "$QD/allpass" "$QNOW" 85
run_quota_guard "$QD/allpass/quota-snapshot.tsv" quota-allpass-warn --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-allpass-warn-pass" 0
mk_quota_snap "$QD/allpass" "$QNOW" 10
run_quota_guard "$QD/allpass/quota-snapshot.tsv" quota-allpass-below --lane build --ticket quota-1 --task-class build --dir "$REPO"
q_rc "quota-allpass-below-pass" 0
q_absent "quota-switch-absent-after-all-pass" "$QD/allpass/quota-switch.tsv"

# 50. switch-log append failure (M1c ride-along): read-only snapshot dir
# makes the quota-switch.tsv append fail; the guard still exits 64 with
# the quota FAIL line, the WARN line lands, and no raw 'Permission denied'
# leaks from the brace-group redirection.
mkdir -p "$QD/switch-ro"
mk_quota_snap "$QD/switch-ro" "$QNOW" 97
chmod a-w "$QD/switch-ro"
run_quota_guard "$QD/switch-ro/quota-snapshot.tsv" quota-switch-ro --lane build --ticket quota-1 --task-class build --dir "$REPO"
chmod u+w "$QD/switch-ro"
q_rc "quota-switch-append-fail-still-64" 64
q_has "quota-switch-append-fail-quota-line" "dispatch-guard: FAIL: quota max=97%"
q_has "quota-switch-append-fail-warn" "WARN: quota: cannot append switch log"
if grep -qF "Permission denied" "$TMP/quota-switch-ro.err"; then
  echo "NOT OK: quota-switch-append-fail leaked raw 'Permission denied':"; cat "$TMP/quota-switch-ro.err"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: quota-switch-append-fail-no-raw-leak"; PASS=$((PASS+1))
fi
q_absent "quota-switch-append-fail-no-switch-file" "$QD/switch-ro/quota-switch.tsv"

# 51. token-scope snapshot enforcement (G4): per-case fixtures via
# TOKEN_SCOPE_SNAPSHOT_FILE, each dir also carries a fresh below-warn quota
# snapshot so the quota block stays silent-green and token is isolated.
# Token refusals must never write quota-switch.tsv (no switch-log write).
mk_token_snap() { # <dir> <ts_epoch> <verdict> <kind> <bad>
  mkdir -p "$1"
  { printf '# token-scope\t1\n'
    printf 'ts_epoch\tverdict\tkind\tbad_scopes\n'
    printf '%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5"
  } >"$1/token-scope.tsv"
  { printf '# quota-snapshot\t1\n'
    printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
    printf '%s\t2026-12-27T00:00:00Z\trolling\t10\t-\tok\n' "$(date +%s)"
  } >"$1/quota-snapshot.tsv"
}
run_token_guard() { # <dir> <name> <guard args...>
  TDIR="$1"; TNAME="$2"; shift 2
  TRC=0
  TOKEN_SCOPE_SNAPSHOT_FILE="$TDIR/token-scope.tsv" QUOTA_SNAPSHOT_FILE="$TDIR/quota-snapshot.tsv" \
    bash "$GUARD" "$@" >"$TMP/$TNAME.out" 2>"$TMP/$TNAME.err" || TRC=$?
}
t_rc() { # <label> <want-rc>
  if [ "$TRC" = "$2" ]; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 want rc=$2 got rc=$TRC err:"; cat "$TMP/$TNAME.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
t_has() { # <label> <needle>
  if grep -qF -- "$2" "$TMP/$TNAME.err"; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 missing '$2' in $TMP/$TNAME.err:"; cat "$TMP/$TNAME.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
t_prefix() { # <label>
  if grep -qE '^dispatch-guard: FAIL: token-scope ' "$TMP/$TNAME.err"; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 missing token-scope FAIL prefix:"; cat "$TMP/$TNAME.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
t_absent() { # <label> <path>
  if [ ! -e "$2" ]; then echo "ok: $1"; PASS=$((PASS+1)); else echo "NOT OK: $1 should be absent: $2"; cat "$2"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
}
TD="$TMP/token-cases"
mkdir -p "$TD"
TNOW="$(date +%s)"

# fresh FAIL + build lane: refuse 64 with token-scope prefix, no switch log
mk_token_snap "$TD/build-fail" "$TNOW" FAIL classic admin:org
run_token_guard "$TD/build-fail" token-build-fail --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-build-fresh-fail-64" 64
t_prefix "token-build-fresh-fail-prefix"
t_has "token-build-fresh-fail-bad" "bad_scopes=admin:org"
t_has "token-build-fresh-fail-refresh" "refresh: scripts/doctor.sh --network"
t_absent "token-build-fail-no-switch-log" "$TD/build-fail/quota-switch.tsv"

# fresh FAIL + flagship lane: refuse 64 too (every lane hard-fails)
mk_token_snap "$TD/arch-fail" "$TNOW" FAIL classic delete_repo
run_token_guard "$TD/arch-fail" token-arch-fail --lane architect --ticket token-1 --task-class architecture --dir "$REPO" --architect-reason "build blocked on X"
t_rc "token-arch-fresh-fail-64" 64
t_prefix "token-arch-fresh-fail-prefix"
t_has "token-arch-fresh-fail-bad" "bad_scopes=delete_repo"
t_absent "token-arch-fail-no-switch-log" "$TD/arch-fail/quota-switch.tsv"

# stale FAIL: WARN only, build passes (stale = warn-only by design)
mk_token_snap "$TD/stale-fail" "$((TNOW - 90000))" FAIL classic admin:org
run_token_guard "$TD/stale-fail" token-stale-fail --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-stale-fail-pass" 0
t_has "token-stale-fail-warn" "WARN: token-scope snapshot stale/missing/malformed"

# WARN verdict fresh: WARN only, passes
mk_token_snap "$TD/warn" "$TNOW" WARN fine-grained -
run_token_guard "$TD/warn" token-warn --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-warn-verdict-pass" 0
t_has "token-warn-verdict-warn" "token-scope verdict=WARN"

# malformed snapshot: WARN only, passes
mkdir -p "$TD/malformed"
printf 'garbage-not-a-snapshot\n' >"$TD/malformed/token-scope.tsv"
{ printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '%s\t2026-12-27T00:00:00Z\trolling\t10\t-\tok\n' "$(date +%s)"
} >"$TD/malformed/quota-snapshot.tsv"
run_token_guard "$TD/malformed" token-malformed --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-malformed-pass" 0
t_has "token-malformed-warn" "WARN: token-scope snapshot stale/missing/malformed"

# missing snapshot: WARN only, passes
mkdir -p "$TD/missing"
{ printf '# quota-snapshot\t1\n'
  printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus\n'
  printf '%s\t2026-12-27T00:00:00Z\trolling\t10\t-\tok\n' "$(date +%s)"
} >"$TD/missing/quota-snapshot.tsv"
run_token_guard "$TD/missing" token-missing --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-missing-pass" 0
t_has "token-missing-warn" "WARN: token-scope snapshot stale/missing/malformed"

# fresh PASS: silent pass (quota low also silent), no switch log
mk_token_snap "$TD/pass" "$TNOW" PASS classic -
run_token_guard "$TD/pass" token-pass --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-fresh-pass" 0
if [ ! -s "$TMP/token-pass.err" ]; then echo "ok: token-fresh-pass-silent"; PASS=$((PASS+1)); else echo "NOT OK: token-fresh-pass-silent err not empty:"; cat "$TMP/token-pass.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
t_absent "token-fresh-pass-no-switch-log" "$TD/pass/quota-switch.tsv"

# pre-existing switch log untouched by a token refusal (sentinel content)
mk_token_snap "$TD/sentinel" "$TNOW" FAIL classic admin:org
printf 'SENTINEL-SWITCH-ROW\n' >"$TD/sentinel/quota-switch.tsv"
run_token_guard "$TD/sentinel" token-sentinel --lane build --ticket token-1 --task-class build --dir "$REPO"
t_rc "token-sentinel-refusal-64" 64
if [ "$(cat "$TD/sentinel/quota-switch.tsv")" = "SENTINEL-SWITCH-ROW" ]; then echo "ok: token-refusal-switch-log-untouched"; PASS=$((PASS+1)); else echo "NOT OK: token refusal touched switch log:"; cat "$TD/sentinel/quota-switch.tsv"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# guard never invokes the writer/network: no gh call, no writer reference
if grep -qE '(^|[[:space:]])gh[[:space:]]|token-scope-check' "$GUARD"; then
  echo "NOT OK: dispatch-guard.sh references gh/writer invocation"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: guard-no-gh-or-writer-invocation"; PASS=$((PASS+1))
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
