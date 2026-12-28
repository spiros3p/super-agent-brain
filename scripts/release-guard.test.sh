#!/usr/bin/env bash
# Fixture matrix for scripts/release-guard.sh. Uses the platform guard in this repo.
set -euo pipefail

PLATFORM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
REAL_GUARD="$PLATFORM_ROOT/scripts/release-guard.sh"
[ -f "$REAL_GUARD" ] || { echo "test: missing $REAL_GUARD" >&2; exit 2; }
GUARD="$REAL_GUARD"
PLAT_LOG="$PLATFORM_ROOT/.opencode-exec/dispatch-log.tsv"
CREATED_LOG=0
if [ ! -f "$PLAT_LOG" ]; then
  mkdir -p "$PLATFORM_ROOT/.opencode-exec"
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$PLAT_LOG"
  CREATED_LOG=1
fi

TMP="$(mktemp -d /tmp/release-guard-test.XXXXXX)"
cleanup() {
  if [ "$CREATED_LOG" -eq 1 ]; then
    rm -f "$PLAT_LOG"
    rmdir "$PLATFORM_ROOT/.opencode-exec" 2>/dev/null || true
  elif [ -f "$PLAT_LOG" ]; then
    if awk -F'\t' 'NR==1 || $7 !~ /^release-r[0-9]+-v0\.15\.0(-[A-Za-z0-9.-]*)?$/' "$PLAT_LOG" >"$TMP/clean.tsv"; then
      cat "$TMP/clean.tsv" >"$PLAT_LOG" || true
    fi
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

VERSION="v0.15.0"
VER_NOV="${VERSION#v}"

ticket_for() { # $1=repo dir -> release-<slug>-v<ver>
  printf 'release-%s-v%s' "$(basename "$1")" "$VER_NOV"
}

write_log_row() { # $1=log file $2=ticket
  local log="$1" t="$2"
  if [ ! -f "$log" ]; then
    printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$log"
  fi
  printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\thigh\t%s\tconfig\t-\n' "$t" >>"$log"
}

seed_ticket() { # $1=repo dir
  write_log_row "$PLAT_LOG" "$(ticket_for "$1")"
}

make_repo() {
  # $1 = dir name; service repo on dev, release files at 0.15.0, origin/dev at base.
  local dir="$TMP/$1"
  mkdir -p "$dir/docs"
  git -C "$TMP" init -q -b dev "$1" 2>/dev/null || { git init -q "$dir"; git -C "$dir" checkout -q -b dev; }
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "test"
  git -C "$dir" config commit.gpgsign false
  printf '{"name":"svc","version":"0.15.0"}\n' >"$dir/package.json"
  printf '{"name":"svc","version":"0.15.0","lockfileVersion":3,"packages":{"":{"name":"svc","version":"0.15.0"}}}\n' >"$dir/package-lock.json"
  printf '# Changelog\n\n## [0.15.0] - 2026-11-20\n\n- entry\n' >"$dir/CHANGELOG.md"
  printf '# Runbook\n' >"$dir/docs/RELEASE_RUNBOOK.md"
  git -C "$dir" add -A
  git -C "$dir" commit -qm "base"
  git -C "$dir" update-ref refs/remotes/origin/dev HEAD
  printf '%s' "$dir"
}

PASS=0
FAIL_COUNT=0
expect_pass() { # $1=name $2=repo
  local name="$1" repo="$2" t
  t="$(ticket_for "$repo")"
  if (cd "$repo" && bash "$GUARD" "$VERSION" "$t" >/dev/null 2>"$TMP/$name.err"); then
    echo "ok: $name (pass as expected)"
    PASS=$((PASS+1))
  else
    echo "NOT OK: $name should PASS but failed:"
    cat "$TMP/$name.err"
    FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
expect_fail() { # $1=name $2=repo [$3=pattern] [$4=ticket-override] [$5=version-override]
  local name="$1" repo="$2" pat="${3:-}" t v
  t="${4:-$(ticket_for "$repo")}"
  v="${5:-$VERSION}"
  if (cd "$repo" && bash "$GUARD" "$v" "$t" >/dev/null 2>"$TMP/$name.err"); then
    echo "NOT OK: $name should FAIL but passed"
    FAIL_COUNT=$((FAIL_COUNT+1))
  else
    if [ -n "$pat" ] && ! grep -qF "$pat" "$TMP/$name.err"; then
      echo "NOT OK: $name failed without expected message [$pat]:"
      cat "$TMP/$name.err"
      FAIL_COUNT=$((FAIL_COUNT+1))
    else
      echo "ok: $name (failed as expected)"
      PASS=$((PASS+1))
    fi
  fi
}

# 1. pass on dev, dirty allowed file
R1="$(make_repo r1)"; seed_ticket "$R1"
printf '# Runbook\n\n- v0.15.0 step\n' >"$R1/docs/RELEASE_RUNBOOK.md"
expect_pass "pass-dev" "$R1"

# 2. pass on ticket branch, dirty allowed file
R2="$(make_repo r2)"; seed_ticket "$R2"
git -C "$R2" checkout -qb "opencode/$(ticket_for "$R2")"
printf '# Runbook\n\n- v0.15.0 step\n' >"$R2/docs/RELEASE_RUNBOOK.md"
expect_pass "pass-ticket-branch" "$R2"

# 2b. build-fallback row passes (audit3 #4: governor/role-scope accept it).
R29="$(make_repo r29)"
printf '1763630000\t2026-11-20T00:00:00Z\tbuild-fallback\tbuild\tnvidia/stepfun-ai/step-5-preview\thigh\t%s\tconfig\t-\n' "$(ticket_for "$R29")" >>"$PLAT_LOG"
printf '# Runbook\n\n- v0.15.0 step\n' >"$R29/docs/RELEASE_RUNBOOK.md"
expect_pass "pass-build-fallback" "$R29"

# 3. pass fully committed (clean tree, committed range only allowed files)
R3="$(make_repo r3)"; seed_ticket "$R3"
printf '# Runbook\n\n- v0.15.0 step\n' >"$R3/docs/RELEASE_RUNBOOK.md"
git -C "$R3" add -A; git -C "$R3" commit -qm "release prep"
expect_pass "pass-committed-clean" "$R3"

# 4. wrong branch
R4="$(make_repo r4)"; seed_ticket "$R4"
git -C "$R4" checkout -qb "feature/foo"
printf '# Runbook\n\n- v0.15.0 step\n' >"$R4/docs/RELEASE_RUNBOOK.md"
expect_fail "wrong-branch" "$R4" "must run on dev or opencode/"

# 5. disallowed dirty file
R5="$(make_repo r5)"; seed_ticket "$R5"
printf 'evil\n' >"$R5/evil.js"
expect_fail "disallowed-untracked" "$R5" "disallowed change"

# 6. committed disallowed + dirty allowed still fails
R6="$(make_repo r6)"; seed_ticket "$R6"
printf 'evil\n' >"$R6/src-evil.js"
git -C "$R6" add -A; git -C "$R6" commit -qm "evil commit"
printf '# Runbook\n\n- step\n' >"$R6/docs/RELEASE_RUNBOOK.md"
expect_fail "committed-disallowed" "$R6" "disallowed change"

# 7. rename fails
R7="$(make_repo r7)"; seed_ticket "$R7"
git -C "$R7" mv CHANGELOG.md docs/MOVED.md
expect_fail "rename" "$R7" "rename/copy not allowed"

# 8. missing changelog (deleted, committed: guard reads HEAD)
R8="$(make_repo r8)"; seed_ticket "$R8"
git -C "$R8" rm -q CHANGELOG.md
printf '# Runbook\n\n- step\n' >"$R8/docs/RELEASE_RUNBOOK.md"
git -C "$R8" add -A; git -C "$R8" commit -qm "bad: drop changelog"
expect_fail "missing-changelog" "$R8" "missing CHANGELOG.md"

# 9. version substring (0.15.01 only, committed)
R9="$(make_repo r9)"; seed_ticket "$R9"
printf '# Changelog\n\n## [0.15.01] - 2026-11-20\n\n- other\n' >"$R9/CHANGELOG.md"
printf '# Runbook\n\n- step\n' >"$R9/docs/RELEASE_RUNBOOK.md"
git -C "$R9" add -A; git -C "$R9" commit -qm "bad: substring changelog"
expect_fail "version-substring" "$R9" "no ## heading"

# 10. changelog -rc suffix must not count for stable (committed)
R10="$(make_repo r10)"; seed_ticket "$R10"
printf '# Changelog\n\n## [0.15.0-rc1] - 2026-11-20\n\n- entry\n' >"$R10/CHANGELOG.md"
printf '# Runbook\n\n- step\n' >"$R10/docs/RELEASE_RUNBOOK.md"
git -C "$R10" add -A; git -C "$R10" commit -qm "bad: rc changelog"
expect_fail "changelog-rc" "$R10" "no ## heading"

# 11. version arg with -rc rejected
R11="$(make_repo r11)"
T11="release-r11-v0.15.0-rc1"
write_log_row "$PLAT_LOG" "$T11"
printf '# Runbook\n\n- step\n' >"$R11/docs/RELEASE_RUNBOOK.md"
expect_fail "version-rc-arg" "$R11" "prerelease suffix not allowed" "$T11" "v0.15.0-rc1"

# 12. lock root mismatch (committed: guard reads HEAD)
R12="$(make_repo r12)"; seed_ticket "$R12"
printf '{"name":"svc","version":"0.14.0","lockfileVersion":3,"packages":{"":{"name":"svc","version":"0.15.0"}}}\n' >"$R12/package-lock.json"
printf '# Runbook\n\n- step\n' >"$R12/docs/RELEASE_RUNBOOK.md"
git -C "$R12" add -A; git -C "$R12" commit -qm "bad: lock root"
expect_fail "lock-mismatch" "$R12" "package-lock.json version"

# 13. lock packages[""].version mismatch (root ok, nested bad, committed)
R13="$(make_repo r13)"; seed_ticket "$R13"
printf '{"name":"svc","version":"0.15.0","lockfileVersion":3,"packages":{"":{"name":"svc","version":"0.14.0"}}}\n' >"$R13/package-lock.json"
printf '# Runbook\n\n- step\n' >"$R13/docs/RELEASE_RUNBOOK.md"
git -C "$R13" add -A; git -C "$R13" commit -qm "bad: lock nested"
expect_fail "lock-packages-mismatch" "$R13" 'packages[""].version'

# 14. lock deletion fails (file required, committed)
R14="$(make_repo r14)"; seed_ticket "$R14"
git -C "$R14" rm -q package-lock.json
printf '# Runbook\n\n- step\n' >"$R14/docs/RELEASE_RUNBOOK.md"
git -C "$R14" add -A; git -C "$R14" commit -qm "bad: drop lock"
expect_fail "lock-deletion" "$R14" "missing package-lock.json"

# 15. forged repo log still fails (platform log lacks row; repo-top logs ignored)
R15="$(make_repo r15)"
mkdir -p "$R15/.opencode-exec"
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$R15/.opencode-exec/dispatch-log.tsv"
write_log_row "$R15/.opencode-exec/dispatch-log.tsv" "$(ticket_for "$R15")"
git -C "$R15" add -A; git -C "$R15" commit -qm "forge repo log"
git -C "$R15" update-ref refs/remotes/origin/dev HEAD
printf '# Runbook\n\n- step\n' >"$R15/docs/RELEASE_RUNBOOK.md"
expect_fail "forged-repo-log" "$R15" "no build row"

# 16. missing build row (fresh ticket never seeded in platform log)
R16="$(make_repo r16)"
printf '# Runbook\n\n- step\n' >"$R16/docs/RELEASE_RUNBOOK.md"
expect_fail "missing-build-row" "$R16" "no build row"

# 17. cross-repo ticket fails exact scope
R17="$(make_repo r17)"; seed_ticket "$R17"
printf '# Runbook\n\n- step\n' >"$R17/docs/RELEASE_RUNBOOK.md"
expect_fail "cross-repo-ticket" "$R17" "must equal" "release-r99-v0.15.0"

# 18. origin/dev missing
R18="$(make_repo r18)"; seed_ticket "$R18"
git -C "$R18" update-ref -d refs/remotes/origin/dev
printf '# Runbook\n\n- step\n' >"$R18/docs/RELEASE_RUNBOOK.md"
expect_fail "origin-dev-missing" "$R18" "origin/dev not found"

# 19. origin/dev not ancestor
R19="$(make_repo r19)"; seed_ticket "$R19"
printf '# Runbook\n\n- step\n' >"$R19/docs/RELEASE_RUNBOOK.md"
git -C "$R19" add -A; git -C "$R19" commit -qm "prep"
git -C "$R19" update-ref refs/remotes/origin/dev HEAD
git -C "$R19" reset -q --hard HEAD~1
printf '# Runbook\n\n- step\n' >"$R19/docs/RELEASE_RUNBOOK.md"
expect_fail "origin-dev-not-ancestor" "$R19" "does not contain origin/dev"

# 20. repo-local copy fails (SCRIPT_ROOT != platform root, inside REPO_TOP)
R20="$(make_repo r20)"; seed_ticket "$R20"
mkdir -p "$R20/scripts"
cp "$REAL_GUARD" "$R20/scripts/release-guard.sh"
git -C "$R20" add -A; git -C "$R20" commit -qm "vendor guard copy"
git -C "$R20" update-ref refs/remotes/origin/dev HEAD
printf '# Runbook\n\n- step\n' >"$R20/docs/RELEASE_RUNBOOK.md"
if (cd "$R20" && bash "$R20/scripts/release-guard.sh" "$VERSION" "$(ticket_for "$R20")" >/dev/null 2>"$TMP/repo-local.err"); then
  echo "NOT OK: repo-local-copy should FAIL but passed"
  FAIL_COUNT=$((FAIL_COUNT+1))
else
  if grep -qF "must run platform-root guard" "$TMP/repo-local.err"; then
    echo "ok: repo-local-copy (failed as expected)"
    PASS=$((PASS+1))
  else
    echo "NOT OK: repo-local-copy failed without expected message:"
    cat "$TMP/repo-local.err"
    FAIL_COUNT=$((FAIL_COUNT+1))
  fi
fi

# 21. trailing whitespace
R21="$(make_repo r21)"; seed_ticket "$R21"
printf '# Runbook\n\n- step   \n' >"$R21/docs/RELEASE_RUNBOOK.md"
expect_fail "trailing-whitespace" "$R21" "whitespace"

# 22. empty changelog body fails (committed: guard reads HEAD)
R22="$(make_repo r22)"; seed_ticket "$R22"
printf '# Changelog\n\n## [0.15.0]\n' >"$R22/CHANGELOG.md"
printf '# Runbook\n\n- step\n' >"$R22/docs/RELEASE_RUNBOOK.md"
git -C "$R22" add -A; git -C "$R22" commit -qm "bad: empty body"
expect_fail "changelog-empty-body" "$R22" "empty body"

# 23. HEAD 0.14.0 masked by working-tree 0.15.0 still fails (guard reads HEAD)
R23="$(make_repo r23)"; seed_ticket "$R23"
printf '{"name":"svc","version":"0.14.0"}\n' >"$R23/package.json"
git -C "$R23" add package.json; git -C "$R23" commit -qm "bad: downgrade HEAD"
printf '{"name":"svc","version":"0.15.0"}\n' >"$R23/package.json"
printf '# Changelog\n\n## [0.15.0] - 2026-11-20\n\n- working tree entry\n' >"$R23/CHANGELOG.md"
expect_fail "head-masked-by-worktree" "$R23" "package.json version"

# 24. malformed package-lock fails parse (committed)
R24="$(make_repo r24)"; seed_ticket "$R24"
printf '{bad\n' >"$R24/package-lock.json"
printf '# Runbook\n\n- step\n' >"$R24/docs/RELEASE_RUNBOOK.md"
git -C "$R24" add -A; git -C "$R24" commit -qm "bad: malformed lock"
expect_fail "lock-malformed" "$R24" "could not parse"

# 25. nested repo-local copy fails (SCRIPT_ROOT inside REPO_TOP)
R25="$(make_repo r25)"; seed_ticket "$R25"
mkdir -p "$R25/tools/x/scripts"
cp "$REAL_GUARD" "$R25/tools/x/scripts/release-guard.sh"
git -C "$R25" add -A; git -C "$R25" commit -qm "vendor nested guard copy"
git -C "$R25" update-ref refs/remotes/origin/dev HEAD
printf '# Runbook\n\n- step\n' >"$R25/docs/RELEASE_RUNBOOK.md"
if (cd "$R25" && bash "$R25/tools/x/scripts/release-guard.sh" "$VERSION" "$(ticket_for "$R25")" >/dev/null 2>"$TMP/repo-nested.err"); then
  echo "NOT OK: repo-nested-copy should FAIL but passed"
  FAIL_COUNT=$((FAIL_COUNT+1))
else
  if grep -qF "must run platform-root guard" "$TMP/repo-nested.err"; then
    echo "ok: repo-nested-copy (failed as expected)"
    PASS=$((PASS+1))
  else
    echo "NOT OK: repo-nested-copy failed without expected message:"
    cat "$TMP/repo-nested.err"
    FAIL_COUNT=$((FAIL_COUNT+1))
  fi
fi

# 26. symlink-alias copy fails (guard reached via symlinked dir still != platform root)
R26="$(make_repo r26)"; seed_ticket "$R26"
mkdir -p "$TMP/realroot/scripts"
cp "$REAL_GUARD" "$TMP/realroot/scripts/release-guard.sh"
ln -s "$TMP/realroot" "$TMP/linkroot"
printf '# Runbook\n\n- step\n' >"$R26/docs/RELEASE_RUNBOOK.md"
if (cd "$R26" && bash "$TMP/linkroot/scripts/release-guard.sh" "$VERSION" "$(ticket_for "$R26")" >/dev/null 2>"$TMP/symlink-alias.err"); then
  echo "NOT OK: symlink-alias-copy should FAIL but passed"
  FAIL_COUNT=$((FAIL_COUNT+1))
else
  if grep -qF "must run platform-root guard" "$TMP/symlink-alias.err"; then
    echo "ok: symlink-alias-copy (failed as expected)"
    PASS=$((PASS+1))
  else
    echo "NOT OK: symlink-alias-copy failed without expected message:"
    cat "$TMP/symlink-alias.err"
    FAIL_COUNT=$((FAIL_COUNT+1))
  fi
fi

# 27. version arg with -beta suffix rejected (any prerelease, not just -rc)
R27="$(make_repo r27)"
T27="release-r27-v0.15.0-beta.1"
write_log_row "$PLAT_LOG" "$T27"
printf '# Runbook\n\n- step\n' >"$R27/docs/RELEASE_RUNBOOK.md"
expect_fail "version-beta-arg" "$R27" "prerelease suffix not allowed" "$T27" "v0.15.0-beta.1"

# 28. large rename range still caught (name-status output exceeds pipe buffer;
# the old `git diff | grep -q .` pipeline died 141 under pipefail and continued).
R28="$(make_repo r28)"; seed_ticket "$R28"
mkdir -p "$R28/olddir"
python3 -c "import pathlib; [pathlib.Path('$R28/olddir/f%05d.txt'%i).write_text('x\n') for i in range(5000)]"
git -C "$R28" add -A; git -C "$R28" commit -qm "base+bulk"
git -C "$R28" update-ref refs/remotes/origin/dev HEAD
git -C "$R28" mv olddir newdir
git -C "$R28" commit -qm "bulk rename"
expect_fail "large-rename-range" "$R28" "rename/copy not allowed"

# 29-30. Python fixture repo (no package.json) passes/fails the release
# guard with its own RELEASE_CMD_<SLUG> (audit-p0 B7 / P1-9 acceptance).
# Fixture brain platform root: copied guard + conf-lib, stub ORCHESTRATOR.md,
# workspace.conf carrying the RELEASE_CMD key, own dispatch-log.tsv.
# The stub asserts RELEASE_VERSION env == 0.15.0 (expected without v).
make_pyplat() { # $1=name $2=workspace.conf line -> prints dir
  local dir="$TMP/$1"
  mkdir -p "$dir/scripts" "$dir/.opencode-exec"
  cp "$REAL_GUARD" "$PLATFORM_ROOT/scripts/conf-lib.sh" "$PLATFORM_ROOT/scripts/ledger-lib.sh" "$dir/scripts/"
  printf '# stub platform root\n' >"$dir/ORCHESTRATOR.md"
  printf '%s\n' "$2" >"$dir/scripts/workspace.conf"
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' \
    >"$dir/.opencode-exec/dispatch-log.tsv"
  printf '%s' "$dir"
}

make_py_repo() { # $1=name $2=release-check.sh body line -> prints dir (no package.json)
  local dir="$TMP/$1"
  mkdir -p "$dir/docs"
  git -C "$TMP" init -q -b dev "$1" 2>/dev/null || { git init -q "$dir"; git -C "$dir" checkout -q -b dev; }
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "test"
  git -C "$dir" config commit.gpgsign false
  printf '[project]\nname = "%s"\nversion = "0.15.0"\n' "$1" >"$dir/pyproject.toml"
  printf 'x = 1\n' >"$dir/main.py"
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"$dir/release-check.sh"
  chmod +x "$dir/release-check.sh"
  printf '# Changelog\n\n## [0.15.0] - 2026-11-20\n\n- entry\n' >"$dir/CHANGELOG.md"
  printf '# Runbook\n' >"$dir/docs/RELEASE_RUNBOOK.md"
  git -C "$dir" add -A
  git -C "$dir" commit -qm "base"
  git -C "$dir" update-ref refs/remotes/origin/dev HEAD
  printf '%s' "$dir"
}

# 29. RELEASE_CMD stub asserting RELEASE_VERSION == expected -> guard passes
# the version gate with no package.json (other gates satisfied as above).
# The conf value carries a further '=' (RELEASE_CHECK=1) to prove
# first-'=' conf_value parsing end to end.
PYPLAT="$(make_pyplat pyplat '# RELEASE_CMD_PYREL=RELEASE_CHECK=1 bash release-check.sh')"
# shellcheck disable=SC2016 # stub body text: $RELEASE_VERSION expands in the stub, not here
PYREL="$(make_py_repo pyrel '[ "$RELEASE_VERSION" = "0.15.0" ]')"
write_log_row "$PYPLAT/.opencode-exec/dispatch-log.tsv" "$(ticket_for "$PYREL")"
printf '# Runbook\n\n- v0.15.0 step\n' >"$PYREL/docs/RELEASE_RUNBOOK.md"
GUARD="$PYPLAT/scripts/release-guard.sh"
expect_pass "py-release-cmd-pass" "$PYREL"

# 30. RELEASE_CMD stub exits 1 -> guard FAILs naming the release command.
PYPLATBAD="$(make_pyplat pyplatbad '# RELEASE_CMD_PYRELBAD=bash release-check.sh')"
# shellcheck disable=SC2016 # stub body text: $RELEASE_VERSION expands in the stub, not here
PYRELBAD="$(make_py_repo pyrelbad '[ "$RELEASE_VERSION" = "0.0.0" ]')"
write_log_row "$PYPLATBAD/.opencode-exec/dispatch-log.tsv" "$(ticket_for "$PYRELBAD")"
printf '# Runbook\n\n- v0.15.0 step\n' >"$PYRELBAD/docs/RELEASE_RUNBOOK.md"
GUARD="$PYPLATBAD/scripts/release-guard.sh"
expect_fail "py-release-cmd-fail" "$PYRELBAD" "release command failed"

# 31. RELEASE_CMD runs BEFORE the allowed-paths gate: a command creating
# a disallowed file fails the guard (side effect validated downstream,
# not bypassing the tree gates).
PYPLATCREATE="$(make_pyplat pyplatcreate '# RELEASE_CMD_PYCREATE=touch evil.txt')"
# shellcheck disable=SC2016 # stub body text: $RELEASE_VERSION expands in the stub, not here
PYCREATE="$(make_py_repo pycreate '[ "$RELEASE_VERSION" = "0.15.0" ]')"
write_log_row "$PYPLATCREATE/.opencode-exec/dispatch-log.tsv" "$(ticket_for "$PYCREATE")"
printf '# Runbook\n\n- v0.15.0 step\n' >"$PYCREATE/docs/RELEASE_RUNBOOK.md"
GUARD="$PYPLATCREATE/scripts/release-guard.sh"
expect_fail "py-release-cmd-create-file" "$PYCREATE" "disallowed change: evil.txt"

# 32. RELEASE_CMD runs BEFORE the whitespace gate: a command appending
# trailing whitespace to an allowed file fails the guard.
PYPLATWS="$(make_pyplat pyplatws "# RELEASE_CMD_PYWS=printf \"x   \\n\" >> docs/RELEASE_RUNBOOK.md")"
# shellcheck disable=SC2016 # stub body text: $RELEASE_VERSION expands in the stub, not here
PYWS="$(make_py_repo pyws '[ "$RELEASE_VERSION" = "0.15.0" ]')"
write_log_row "$PYPLATWS/.opencode-exec/dispatch-log.tsv" "$(ticket_for "$PYWS")"
printf '# Runbook\n\n- v0.15.0 step\n' >"$PYWS/docs/RELEASE_RUNBOOK.md"
GUARD="$PYPLATWS/scripts/release-guard.sh"
expect_fail "py-release-cmd-whitespace" "$PYWS" "whitespace"

# 33. Linked worktree uses the main repo's slug: wt-other of repo main
# resolves RELEASE_CMD_MAIN via the unified repo_slug_of helper, and the
# expected ticket stays release-main-v<ver> (git-common-dir parent).
PYPLATWT="$(make_pyplat pyplatwt '# RELEASE_CMD_MAIN=bash release-check.sh')"
# shellcheck disable=SC2016 # stub body text: $RELEASE_VERSION expands in the stub, not here
MAINREPO="$(make_py_repo main '[ "$RELEASE_VERSION" = "0.15.0" ]')"
WT_TICKET="release-main-v$VER_NOV"
write_log_row "$PYPLATWT/.opencode-exec/dispatch-log.tsv" "$WT_TICKET"
git -C "$MAINREPO" worktree add -q -b "opencode/$WT_TICKET" "$TMP/wt-other" HEAD
printf '# Runbook\n\n- v0.15.0 step\n' >"$TMP/wt-other/docs/RELEASE_RUNBOOK.md"
GUARD="$PYPLATWT/scripts/release-guard.sh"
if (cd "$TMP/wt-other" && bash "$GUARD" "$VERSION" "$WT_TICKET" >/dev/null 2>"$TMP/wt-other.err"); then
  echo "ok: py-release-cmd-worktree-slug (pass as expected)"
  PASS=$((PASS+1))
else
  echo "NOT OK: py-release-cmd-worktree-slug should PASS but failed:"
  cat "$TMP/wt-other.err"
  FAIL_COUNT=$((FAIL_COUNT+1))
fi
GUARD="$REAL_GUARD"

# 34. Rotated-only build row (B8): build row only in the stub platform's
# dispatch-log.tsv.1.gz passes the platform-root log gate.
PYPLATROT="$(make_pyplat pyplatrot '# RELEASE_CMD_PYROT=true')"
PYROT="$(make_py_repo pyrot '[ "$RELEASE_VERSION" = "0.15.0" ]')"
{
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n'
  printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\thigh\t%s\tconfig\t-\n' "$(ticket_for "$PYROT")"
} | gzip >"$PYPLATROT/.opencode-exec/dispatch-log.tsv.1.gz"
printf '# Runbook\n\n- v0.15.0 step\n' >"$PYROT/docs/RELEASE_RUNBOOK.md"
GUARD="$PYPLATROT/scripts/release-guard.sh"
expect_pass "py-rotated-only-build-row" "$PYROT"
GUARD="$REAL_GUARD"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
