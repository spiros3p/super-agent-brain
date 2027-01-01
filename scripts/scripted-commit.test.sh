#!/usr/bin/env bash
# Tests for scripts/scripted-commit.sh (audit-p0 G7). No network: local
# bare-remote fixtures only. Covers: clean commit+push (tip == printed
# sha, template message), planted credential blocks (21, unstaged
# restored, no commit), private-key header blocks, no-changes 10,
# wrong-branch (main/dev/production/mismatched) 22, pre-commit-hook
# failure 24, push failure 23 with local commit present, platform-root
# exempt sweep (ATTENTION/RISK-LOG unstaged post add -A; exempt-only
# dirt -> 10), fake gitleaks shim on PATH (staged finding blocks +
# invocation logged; clean shim passes; git-mode range scan catches a
# previous unpushed commit and blocks the push; detect-fallback range
# scan blocks on range-diff content; recorded-base/origin-HEAD range
# resolution excludes a historical marker on the base), message template.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripted-commit.sh
. "$HERE/scripted-commit.sh"

TMP="$(mktemp -d /tmp/scripted-commit-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 want [$3] got [$2]"; fi }

mkrepo() { # <name> <branch>
  local dir="$TMP/$1" bare="$TMP/$1.git"
  git init -q -b main "$dir" 2>/dev/null || git init -q "$dir"
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "test"
  git -C "$dir" config commit.gpgsign false
  printf 'base\n' >"$dir/file.txt"
  git -C "$dir" add -A
  git -C "$dir" commit -qm "init"
  git init -q --bare "$bare"
  git -C "$dir" remote add origin "$bare"
  git -C "$dir" push -q -u origin main
  if [ "$2" != "main" ]; then git -C "$dir" checkout -qb "$2"; fi
  printf '%s' "$dir"
}

# Clean gitleaks stub on PATH from the start (scanner 2 is required,
# audit-fixes S1); later shim section overrides per-case via PATH.
CLEANBIN="$TMP/cleanbin"; mkdir -p "$CLEANBIN"
printf '#!/usr/bin/env bash\nexit 0\n' >"$CLEANBIN/gitleaks"; chmod +x "$CLEANBIN/gitleaks"
export PATH="$CLEANBIN:$PATH"

# Message template.
check "message-template" "$(scripted_commit_message_of build t1)" "build(t1): sabo dispatch"

# Clean change commits + pushes; tip == printed sha; template message.
R="$(mkrepo clean opencode/t-clean)"
printf 'work\n' >>"$R/file.txt"
out="$(scripted_commit_push "$R" opencode/t-clean t-clean "$(scripted_commit_message_of build t-clean)" 2>"$TMP/clean.err")"; rc=$?
check "clean-rc0" "$rc" "0"
check "clean-sha-is-40hex" "$(printf '%s' "$out" | grep -cE '^[0-9a-f]{40}$')" "1"
check "clean-stdout-only-sha" "$(printf '%s\n' "$out" | grep -c .)" "1"
check "clean-bare-tip-eq-sha" "$(git --git-dir="$TMP/clean.git" rev-parse refs/heads/opencode/t-clean)" "$out"
check "clean-commit-message" "$(git -C "$R" log -1 --format=%s)" "build(t-clean): sabo dispatch"
grep -qF "credential scan 1/2: check-brief-secrets.sh" "$TMP/clean.err" && ok "clean-logs-scanner1" || bad "clean-logs-scanner1"
grep -qF "gitleaks" "$TMP/clean.err" && ok "clean-logs-scanner2-outcome" || bad "clean-logs-scanner2-outcome"

# Planted realistic credential blocks (21), unstaged restored, no commit.
R="$(mkrepo cred opencode/t-cred)"
printf 'token = "ghp_abcDEF1234567890abcDEF1234567890"\n' >"$R/planted.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-cred t-cred "build(t-cred): sabo dispatch" 2>"$TMP/cred.err")" && rc=0 || rc=$?
check "cred-rc21" "$rc" "21"
check "cred-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
check "cred-stdout-empty" "$out" ""
if git -C "$R" diff --cached --quiet; then ok "cred-unstaged-restored"; else bad "cred-unstaged-restored"; fi
[ -f "$R/planted.txt" ] && ok "cred-worktree-kept" || bad "cred-worktree-kept"
git --git-dir="$TMP/cred.git" rev-parse --verify --quiet refs/heads/opencode/t-cred >/dev/null && bad "cred-nothing-pushed" || ok "cred-nothing-pushed"

# Second planted kind: private-key header sample blocks.
R="$(mkrepo pkey opencode/t-pkey)"
printf -- '-----BEGIN PRIVATE KEY-----\nZm9v\n-----END PRIVATE KEY-----\n' >"$R/key.pem"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-pkey t-pkey "build(t-pkey): sabo dispatch" 2>"$TMP/pkey.err")" && rc=0 || rc=$?
check "pkey-rc21" "$rc" "21"
check "pkey-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
if git -C "$R" diff --cached --quiet; then ok "pkey-unstaged"; else bad "pkey-unstaged"; fi

# No changes -> 10.
R="$(mkrepo nochg opencode/t-nochg)"
out="$(scripted_commit_push "$R" opencode/t-nochg t-nochg "x" 2>/dev/null)" && rc=0 || rc=$?
check "nochg-rc10" "$rc" "10"
check "nochg-no-sha" "$out" ""

# Wrong branch (main) -> 22, nothing staged/committed.
R="$(mkrepo wrong main)"
printf 'work\n' >>"$R/file.txt"
out="$(scripted_commit_push "$R" opencode/t-wrong t-wrong "x" 2>"$TMP/wrong.err")" && rc=0 || rc=$?
check "wrong-rc22" "$rc" "22"
if git -C "$R" diff --cached --quiet; then ok "wrong-nothing-staged"; else bad "wrong-nothing-staged"; fi

# Protected branches dev/production refuse (22) even when expected == cur.
for _prot in dev production; do
  R="$(mkrepo "prot-$_prot" "$_prot")"
  printf 'work\n' >>"$R/file.txt"
  head_before="$(git -C "$R" rev-parse HEAD)"
  out="$(scripted_commit_push "$R" "$_prot" "t-prot-$_prot" "x" 2>"$TMP/prot-$_prot.err")" && rc=0 || rc=$?
  check "protected-$_prot-rc22" "$rc" "22"
  check "protected-$_prot-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
  if git -C "$R" diff --cached --quiet; then ok "protected-$_prot-nothing-staged"; else bad "protected-$_prot-nothing-staged"; fi
done

# Mismatched expected branch (non-protected cur) -> 22.
R="$(mkrepo mismatch opencode/t-actual)"
printf 'work\n' >>"$R/file.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-other t-mismatch "x" 2>"$TMP/mismatch.err")" && rc=0 || rc=$?
check "mismatch-rc22" "$rc" "22"
check "mismatch-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
if git -C "$R" diff --cached --quiet; then ok "mismatch-nothing-staged"; else bad "mismatch-nothing-staged"; fi

# Failing pre-commit hook -> 24, unstaged restored, no commit, no push.
R="$(mkrepo hookfail opencode/t-hook)"
printf '#!/bin/sh\nexit 1\n' >"$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
printf 'work\n' >>"$R/file.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-hook t-hook "build(t-hook): sabo dispatch" 2>"$TMP/hook.err")" && rc=0 || rc=$?
check "hookfail-rc24" "$rc" "24"
check "hookfail-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
check "hookfail-stdout-empty" "$out" ""
if git -C "$R" diff --cached --quiet; then ok "hookfail-unstaged-restored"; else bad "hookfail-unstaged-restored"; fi
if git --git-dir="$TMP/hookfail.git" rev-parse --verify --quiet refs/heads/opencode/t-hook >/dev/null 2>&1; then bad "hookfail-nothing-pushed"; else ok "hookfail-nothing-pushed"; fi

# Push failure (bad remote) -> 23 with local commit present + sha printed.
R="$(mkrepo pushfail opencode/t-pushfail)"
git -C "$R" remote set-url origin "$TMP/does-not-exist.git"
printf 'work\n' >>"$R/file.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-pushfail t-pushfail "build(t-pushfail): sabo dispatch" 2>"$TMP/pushfail.err")" && rc=0 || rc=$?
check "pushfail-rc23" "$rc" "23"
check "pushfail-sha-is-head" "$out" "$(git -C "$R" rev-parse HEAD)"
if [ "$(git -C "$R" rev-parse HEAD)" != "$head_before" ]; then ok "pushfail-local-commit-exists"; else bad "pushfail-local-commit-exists"; fi
grep -qF "$out" "$TMP/pushfail.err" && ok "pushfail-loud-stderr-sha" || bad "pushfail-loud-stderr-sha"

# PF5 local-only (v1 step 7): NO origin -> local commit is the success
# endpoint (rc0, sha on stdout, 'local commit only'); push_range too.
R="$(mkrepo localonly opencode/t-localonly)"
git -C "$R" remote remove origin
printf 'work\n' >>"$R/file.txt"
out="$(scripted_commit_push "$R" opencode/t-localonly t-localonly "build(t-localonly): sabo dispatch" 2>"$TMP/localonly.err")" && rc=0 || rc=$?
check "localonly-rc0" "$rc" "0"
check "localonly-sha-is-head" "$out" "$(git -C "$R" rev-parse HEAD)"
grep -qF "local commit only" "$TMP/localonly.err" && ok "localonly-loud-marker" || bad "localonly-loud-marker"
if git -C "$R" remote get-url origin >/dev/null 2>&1; then bad "localonly-no-origin-fixture"; else ok "localonly-no-origin-fixture"; fi
printf 'ahead work\n' >>"$R/file.txt"
git -C "$R" add -A
git -C "$R" commit -qm "agent ahead commit"
out="$(scripted_push_range "$R" opencode/t-localonly t-localonly 2>"$TMP/localonly-range.err")" && rc=0 || rc=$?
check "localonly-range-rc0" "$rc" "0"
check "localonly-range-sha-is-head" "$out" "$(git -C "$R" rev-parse HEAD)"
grep -qF "local commit only" "$TMP/localonly-range.err" && ok "localonly-range-marker" || bad "localonly-range-marker"

# Platform-root exempt sweep: brain-layout fixture (helper copy under
# scripts/ makes the fixture dir the helper's repo root). Exempt-only
# dirt -> 10 with nothing staged; exempt + task dirt -> commit excludes
# ATTENTION.md/RISK-LOG.md (git show --name-only) and the exempt files
# remain modified unstaged in the tree.
BRAIN="$TMP/brain"
mkdir -p "$BRAIN/scripts"
cp "$HERE/scripted-commit.sh" "$HERE/check-brief-secrets.sh" "$BRAIN/scripts/"
git init -q -b main "$BRAIN" 2>/dev/null || git init -q "$BRAIN"
git -C "$BRAIN" config user.email "test@example.com"
git -C "$BRAIN" config user.name "test"
git -C "$BRAIN" config commit.gpgsign false
printf 'live\n' >"$BRAIN/ATTENTION.md"
printf 'live\n' >"$BRAIN/RISK-LOG.md"
printf 'base\n' >"$BRAIN/task.txt"
git -C "$BRAIN" add -A
git -C "$BRAIN" commit -qm "init brain"
git init -q --bare "$TMP/brain.git"
git -C "$BRAIN" remote add origin "$TMP/brain.git"
git -C "$BRAIN" push -q -u origin main
git -C "$BRAIN" checkout -qb opencode/t-brain
printf 'live-dirty\n' >>"$BRAIN/ATTENTION.md"
printf 'live-dirty\n' >>"$BRAIN/RISK-LOG.md"
brain_head_before="$(git -C "$BRAIN" rev-parse HEAD)"
out="$( ( . "$BRAIN/scripts/scripted-commit.sh"; scripted_commit_push "$BRAIN" opencode/t-brain t-brain "build(t-brain): sabo dispatch" ) 2>"$TMP/brain-exempt.err")" && rc=0 || rc=$?
check "brain-exempt-only-rc10" "$rc" "10"
check "brain-exempt-only-no-commit" "$(git -C "$BRAIN" rev-parse HEAD)" "$brain_head_before"
check "brain-exempt-only-stdout-empty" "$out" ""
if git -C "$BRAIN" diff --cached --quiet; then ok "brain-exempt-only-nothing-staged"; else bad "brain-exempt-only-nothing-staged"; fi
printf 'work\n' >>"$BRAIN/task.txt"
out="$(
  (
    # shellcheck disable=SC1091
    . "$BRAIN/scripts/scripted-commit.sh"
    scripted_commit_push "$BRAIN" opencode/t-brain t-brain "build(t-brain): sabo dispatch"
  ) 2>"$TMP/brain.err"
)" && rc=0 || rc=$?
check "brain-commit-rc0" "$rc" "0"
check "brain-bare-tip-eq-sha" "$(git --git-dir="$TMP/brain.git" rev-parse refs/heads/opencode/t-brain)" "$out"
_brain_files="$(git -C "$BRAIN" show --name-only --format= HEAD)"
case "$_brain_files" in
  *ATTENTION.md*|*RISK-LOG.md*) bad "brain-commit-excludes-exempt" ;;
  *task.txt*) ok "brain-commit-excludes-exempt" ;;
  *) bad "brain-commit-excludes-exempt" ;;
esac
case "$_brain_files" in
  *ATTENTION.md*) bad "brain-commit-no-attention" ;;
  *) ok "brain-commit-no-attention" ;;
esac
_brain_porcelain="$(git -C "$BRAIN" status --porcelain)"
case "$_brain_porcelain" in
  *"ATTENTION.md"*|*"RISK-LOG.md"*) ok "brain-exempt-stay-dirty" ;;
  *) bad "brain-exempt-stay-dirty" ;;
esac
if git -C "$BRAIN" diff --cached --quiet && git -C "$BRAIN" diff --quiet -- task.txt; then ok "brain-task-committed-exempt-unstaged"; else bad "brain-task-committed-exempt-unstaged"; fi

# Fake gitleaks shim on PATH: finding blocks (21) + invocation logged.
SHIMDIR="$TMP/shimbin"; mkdir -p "$SHIMDIR"
cat >"$SHIMDIR/gitleaks" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GITLEAKS_LOG:?}"
case "$*" in
  *"--help"*)
    if [ "${GITLEAKS_NO_GIT_SUBCMD:-0}" = "1" ] && [ "${1:-}" = "git" ]; then
      printf 'usage: gitleaks git (no options listed)\n'; exit 0
    fi
    printf 'commands: detect git\ndetect --source --no-git --redact\ngit --log-opts --redact\n'; exit 0 ;;
esac
case "${1:-}" in
  git)
    if [ "${GITLEAKS_RANGE_CONTENT:-0}" = "1" ]; then
      _range=""
      for _a in "$@"; do case "$_a" in --log-opts=*) _range="${_a#--log-opts=}" ;; esac; done
      if [ -n "$_range" ] && git log -p "$_range" 2>/dev/null | grep -a -q "range-marker"; then exit 1; fi
      exit 0
    fi
    exit "${GITLEAKS_RANGE_RC:-0}" ;;
  detect)
    printf 'staged-content-seen\n' >>"${GITLEAKS_LOG:?}"
    if [ -n "${3:-}" ] && grep -a -q "range-marker" "${3:-/dev/null}" 2>/dev/null; then exit 1; fi
    exit "${GITLEAKS_SHIM_RC:-0}" ;;
esac
exit 0
EOF
chmod +x "$SHIMDIR/gitleaks"
export GITLEAKS_LOG="$TMP/gitleaks.log"; : >"$GITLEAKS_LOG"
R="$(mkrepo glfail opencode/t-glfail)"
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_SHIM_RC=1 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glfail t-glfail "build(t-glfail): sabo dispatch" 2>"$TMP/glfail.err")" && rc=0 || rc=$?
check "gitleaks-finding-rc21" "$rc" "21"
grep -qF "detect --source" "$GITLEAKS_LOG" && ok "gitleaks-invocation-logged" || bad "gitleaks-invocation-logged"
grep -qF "gitleaks" "$TMP/glfail.err" && ok "gitleaks-block-logged" || bad "gitleaks-block-logged"
if git -C "$R" diff --cached --quiet; then ok "gitleaks-unstaged-restored"; else bad "gitleaks-unstaged-restored"; fi

# Clean gitleaks shim passes through to commit+push.
: >"$GITLEAKS_LOG"
R="$(mkrepo glclean opencode/t-glclean)"
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_SHIM_RC=0 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glclean t-glclean "build(t-glclean): sabo dispatch" 2>"$TMP/glclean.err")" && rc=0 || rc=$?
check "gitleaks-clean-rc0" "$rc" "0"
check "gitleaks-clean-bare-tip" "$(git --git-dir="$TMP/glclean.git" rev-parse refs/heads/opencode/t-glclean)" "$out"
if grep -qF "git --log-opts=4b825dc642cb6eb9a060e54bf8d69288fbee4904..HEAD --redact" "$GITLEAKS_LOG"; then ok "gitleaks-range-invocation-shape"; else bad "gitleaks-range-invocation-shape"; fi

# Range scan (git mode) catches a PREVIOUS unpushed local commit: staged
# scan of the new innocent commit passes, range scan fails -> 21, no
# push (bare tip unchanged/absent), helper commit stays local.
: >"$GITLEAKS_LOG"
R="$(mkrepo glrange opencode/t-glrange)"
printf 'range-marker previous\n' >"$R/prev.txt"
git -C "$R" add prev.txt
git -C "$R" commit -qm "prev local"
_prev_sha="$(git -C "$R" rev-parse HEAD)"
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_SHIM_RC=0 GITLEAKS_RANGE_RC=1 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glrange t-glrange "build(t-glrange): sabo dispatch" 2>"$TMP/glrange.err")" && rc=0 || rc=$?
check "gitleaks-range-finding-rc21" "$rc" "21"
check "gitleaks-range-stdout-empty" "$out" ""
if grep -qF "git --log-opts=4b825dc642cb6eb9a060e54bf8d69288fbee4904..HEAD" "$GITLEAKS_LOG"; then ok "gitleaks-range-git-invocation"; else bad "gitleaks-range-git-invocation"; fi
if grep -qF "credential range scan" "$TMP/glrange.err"; then ok "gitleaks-range-block-logged"; else bad "gitleaks-range-block-logged"; fi
if [ "$(git -C "$R" rev-parse HEAD)" != "$_prev_sha" ]; then ok "gitleaks-range-commit-stays-local"; else bad "gitleaks-range-commit-stays-local"; fi
if git --git-dir="$TMP/glrange.git" rev-parse --verify --quiet refs/heads/opencode/t-glrange >/dev/null 2>&1; then bad "gitleaks-range-nothing-pushed"; else ok "gitleaks-range-nothing-pushed"; fi

# Range scan fallback (no git subcommand advertised): detect --no-git on
# the range-diff tempfile; the previous commit's marker in that diff
# blocks the push (21) even though the staged scan passed.
: >"$GITLEAKS_LOG"
R="$(mkrepo glfallback opencode/t-glfallback)"
printf 'range-marker previous\n' >"$R/prev.txt"
git -C "$R" add prev.txt
git -C "$R" commit -qm "prev local"
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_NO_GIT_SUBCMD=1 GITLEAKS_SHIM_RC=0 GITLEAKS_RANGE_RC=0 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glfallback t-glfallback "build(t-glfallback): sabo dispatch" 2>"$TMP/glfallback.err")" && rc=0 || rc=$?
check "gitleaks-range-fallback-rc21" "$rc" "21"
_gl_detect_count="$(grep -cF "detect --source" "$GITLEAKS_LOG" || true)"
if [ "$_gl_detect_count" -ge 2 ]; then ok "gitleaks-range-fallback-detect-twice"; else bad "gitleaks-range-fallback-detect-twice"; fi
if git --git-dir="$TMP/glfallback.git" rev-parse --verify --quiet refs/heads/opencode/t-glfallback >/dev/null 2>&1; then bad "gitleaks-range-fallback-nothing-pushed"; else ok "gitleaks-range-fallback-nothing-pushed"; fi

# Recorded-base range: historical marker commit is ON the recorded base
# (origin/main), so origin/main..HEAD excludes it: clean new commit
# pushes (0) and shim argv shows the recorded-base range, not the
# empty tree. Content-aware shim scans only the range it is given.
: >"$GITLEAKS_LOG"
R="$(mkrepo glbase opencode/t-glbase)"
git -C "$R" checkout -q main
printf 'range-marker historical\n' >"$R/prev.txt"
git -C "$R" add prev.txt
git -C "$R" commit -qm "historical marker"
git -C "$R" push -q origin main
git -C "$R" branch -f opencode/t-glbase HEAD
git -C "$R" checkout -q opencode/t-glbase
git -C "$R" config "branch.opencode/t-glbase.opencodeBase" main
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_RANGE_CONTENT=1 GITLEAKS_SHIM_RC=0 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glbase t-glbase "build(t-glbase): sabo dispatch" 2>"$TMP/glbase.err")" && rc=0 || rc=$?
check "gitleaks-recorded-base-rc0" "$rc" "0"
check "gitleaks-recorded-base-bare-tip" "$(git --git-dir="$TMP/glbase.git" rev-parse refs/heads/opencode/t-glbase)" "$out"
if grep -qF "git --log-opts=origin/main..HEAD" "$GITLEAKS_LOG"; then ok "gitleaks-recorded-base-range-argv"; else bad "gitleaks-recorded-base-range-argv"; fi
if grep -qF "git --log-opts=4b825dc642cb6eb9a060e54bf8d69288fbee4904..HEAD" "$GITLEAKS_LOG"; then bad "gitleaks-recorded-base-not-empty-tree"; else ok "gitleaks-recorded-base-not-empty-tree"; fi

# Same recorded base, but marker inside the range (previous unpushed
# local commit) still blocks: 21, helper commit kept local unpushed,
# tree clean, nothing pushed.
: >"$GITLEAKS_LOG"
R="$(mkrepo glbaseblock opencode/t-glbaseblock)"
git -C "$R" checkout -q main
printf 'range-marker historical\n' >"$R/prev.txt"
git -C "$R" add prev.txt
git -C "$R" commit -qm "historical marker"
git -C "$R" push -q origin main
git -C "$R" branch -f opencode/t-glbaseblock HEAD
git -C "$R" checkout -q opencode/t-glbaseblock
git -C "$R" config "branch.opencode/t-glbaseblock.opencodeBase" main
printf 'range-marker in-range\n' >"$R/inrange.txt"
git -C "$R" add inrange.txt
git -C "$R" commit -qm "in-range marker"
_prev_sha="$(git -C "$R" rev-parse HEAD)"
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_RANGE_CONTENT=1 GITLEAKS_SHIM_RC=0 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glbaseblock t-glbaseblock "build(t-glbaseblock): sabo dispatch" 2>"$TMP/glbaseblock.err")" && rc=0 || rc=$?
check "gitleaks-recorded-base-inrange-rc21" "$rc" "21"
check "gitleaks-recorded-base-inrange-stdout-empty" "$out" ""
if grep -qF "git --log-opts=origin/main..HEAD" "$GITLEAKS_LOG"; then ok "gitleaks-recorded-base-inrange-argv"; else bad "gitleaks-recorded-base-inrange-argv"; fi
if [ "$(git -C "$R" rev-parse HEAD)" != "$_prev_sha" ]; then ok "gitleaks-recorded-base-inrange-commit-local"; else bad "gitleaks-recorded-base-inrange-commit-local"; fi
check "gitleaks-recorded-base-inrange-tree-clean" "$(git -C "$R" status --porcelain)" ""
if git --git-dir="$TMP/glbaseblock.git" rev-parse --verify --quiet refs/heads/opencode/t-glbaseblock >/dev/null 2>&1; then bad "gitleaks-recorded-base-inrange-nothing-pushed"; else ok "gitleaks-recorded-base-inrange-nothing-pushed"; fi

# origin/HEAD fallback (no recorded base/upstream/origin/<branch>):
# range resolves via symbolic-ref refs/remotes/origin/HEAD, not the
# empty tree.
: >"$GITLEAKS_LOG"
R="$(mkrepo glhead opencode/t-glhead)"
git -C "$R" checkout -q main
printf 'range-marker historical\n' >"$R/prev.txt"
git -C "$R" add prev.txt
git -C "$R" commit -qm "historical marker"
git -C "$R" push -q origin main
git -C "$R" branch -f opencode/t-glhead HEAD
git -C "$R" checkout -q opencode/t-glhead
git -C "$R" remote set-head origin main
printf 'innocent\n' >>"$R/file.txt"
out="$(GITLEAKS_RANGE_CONTENT=1 GITLEAKS_SHIM_RC=0 PATH="$SHIMDIR:$PATH" scripted_commit_push "$R" opencode/t-glhead t-glhead "build(t-glhead): sabo dispatch" 2>"$TMP/glhead.err")" && rc=0 || rc=$?
check "gitleaks-origin-head-rc0" "$rc" "0"
if grep -qF "git --log-opts=refs/remotes/origin/main..HEAD" "$GITLEAKS_LOG"; then ok "gitleaks-origin-head-range-argv"; else bad "gitleaks-origin-head-range-argv"; fi

# Git-failure fail-closed (audit-p0 final review F1): git shim delegated
# to real git except the targeted call, which exits 128. Masked errors
# must never read as clean/empty: status failure -> 24 (never 10);
# diff --cached --text failure -> 24 before scanning, staged left
# staged, planted credential never committed/pushed.
REAL_GIT="$(command -v git)"
GITSHIM="$TMP/gitshim"; mkdir -p "$GITSHIM"
cat >"$GITSHIM/git" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *" status --porcelain "*) [ "\${GITSHIM_FAIL:-}" = "status" ] && exit 128 ;;
  *" diff --cached --text "*) [ "\${GITSHIM_FAIL:-}" = "diff" ] && exit 128 ;;
  *" diff --cached --name-status "*) [ "\${GITSHIM_FAIL:-}" = "names" ] && exit 128 ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$GITSHIM/git"

R="$(mkrepo gitfailstatus opencode/t-gfs)"
printf 'token = "ghp_abcDEF1234567890abcDEF1234567890"\n' >"$R/planted.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(GITSHIM_FAIL=status PATH="$GITSHIM:$PATH" scripted_commit_push "$R" opencode/t-gfs t-gfs "build(t-gfs): sabo dispatch" 2>"$TMP/gfs.err")" && rc=0 || rc=$?
check "gitfail-status-rc24" "$rc" "24"
check "gitfail-status-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
check "gitfail-status-stdout-empty" "$out" ""
grep -qF "git status --porcelain failed" "$TMP/gfs.err" && ok "gitfail-status-loud" || bad "gitfail-status-loud"
if git -C "$R" diff --cached --quiet; then ok "gitfail-status-nothing-staged"; else bad "gitfail-status-nothing-staged"; fi
if git --git-dir="$TMP/gitfailstatus.git" rev-parse --verify --quiet refs/heads/opencode/t-gfs >/dev/null 2>&1; then bad "gitfail-status-nothing-pushed"; else ok "gitfail-status-nothing-pushed"; fi

R="$(mkrepo gitfaildiff opencode/t-gfd)"
printf 'token = "ghp_abcDEF1234567890abcDEF1234567890"\n' >"$R/planted.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(GITSHIM_FAIL=diff PATH="$GITSHIM:$PATH" scripted_commit_push "$R" opencode/t-gfd t-gfd "build(t-gfd): sabo dispatch" 2>"$TMP/gfd.err")" && rc=0 || rc=$?
check "gitfail-diff-rc24" "$rc" "24"
check "gitfail-diff-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
check "gitfail-diff-stdout-empty" "$out" ""
grep -qF "git diff --cached --text failed" "$TMP/gfd.err" && ok "gitfail-diff-loud" || bad "gitfail-diff-loud"
if git -C "$R" diff --cached --quiet; then bad "gitfail-diff-staged-left-staged"; else ok "gitfail-diff-staged-left-staged"; fi
if git --git-dir="$TMP/gitfaildiff.git" rev-parse --verify --quiet refs/heads/opencode/t-gfd >/dev/null 2>&1; then bad "gitfail-diff-nothing-pushed"; else ok "gitfail-diff-nothing-pushed"; fi

# Name-scan failure (S1 fix): git shim failing only the --name-status
# invocation -> rc24, staged left staged, no commit (fail-closed,
# mirrors the staged-diff failure semantics).
R="$(mkrepo gitfailnames opencode/t-gfn)"
printf 'work\n' >>"$R/file.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(GITSHIM_FAIL=names PATH="$GITSHIM:$PATH" scripted_commit_push "$R" opencode/t-gfn t-gfn "build(t-gfn): sabo dispatch" 2>"$TMP/gfn.err")" && rc=0 || rc=$?
check "gitfail-names-rc24" "$rc" "24"
check "gitfail-names-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
check "gitfail-names-stdout-empty" "$out" ""
grep -qF "git diff --cached --name-status -z failed" "$TMP/gfn.err" && ok "gitfail-names-loud" || bad "gitfail-names-loud"
if git -C "$R" diff --cached --quiet; then bad "gitfail-names-staged-left-staged"; else ok "gitfail-names-staged-left-staged"; fi
if git --git-dir="$TMP/gitfailnames.git" rev-parse --verify --quiet refs/heads/opencode/t-gfn >/dev/null 2>&1; then bad "gitfail-names-nothing-pushed"; else ok "gitfail-names-nothing-pushed"; fi

# Path-name refusal (audit-fixes S1): secret-material paths refuse by
# NAME before scanner 1 with staged-block semantics (21, unstaged, no
# commit, paths named only); templates and singular secret-* names pass.
spath_case() { # <name> <path> <content> <want-rc>: sets R
  R="$(mkrepo "$1" "opencode/t-$1")"
  mkdir -p "$R/$(dirname "$2")"
  printf '%s' "$3" >"$R/$2"
  head_before="$(git -C "$R" rev-parse HEAD)"
  out="$(scripted_commit_push "$R" "opencode/t-$1" "$1" "build($1): sabo dispatch" 2>"$TMP/$1.err")" && rc=0 || rc=$?
  check "spath-$1-rc$4" "$rc" "$4"
  if [ "$4" = "21" ]; then
    check "spath-$1-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
    { grep -qF "credential-blocked path" "$TMP/$1.err" || grep -qF "BLOCKED-JUNK-PATH" "$TMP/$1.err"; } && ok "spath-$1-named" || bad "spath-$1-named"
    grep -qF "$2" "$TMP/$1.err" && ok "spath-$1-path-named" || bad "spath-$1-path-named"
    if git -C "$R" diff --cached --quiet; then ok "spath-$1-unstaged"; else bad "spath-$1-unstaged"; fi
    if git --git-dir="$TMP/$1.git" rev-parse --verify --quiet "refs/heads/opencode/t-$1" >/dev/null 2>&1; then bad "spath-$1-nothing-pushed"; else ok "spath-$1-nothing-pushed"; fi
  else
    check "spath-$1-pushed" "$(git --git-dir="$TMP/$1.git" rev-parse refs/heads/opencode/t-$1 2>/dev/null)" "$(git -C "$R" rev-parse HEAD)"
  fi
}
spath_case envroot ".env" "PLAIN=innocuous-value
" 21
spath_case envnested "sub/dir/.env.local" "PLAIN=innocuous-value
" 21
spath_case envtmpl ".env.example" "EXAMPLE=placeholder
" 0
spath_case idrsa "id_rsa" "not-a-real-key-body
" 21
spath_case innocuous "config/normal.json" '{"setting": true}
' 0
spath_case secretsdir "secrets/prod.yaml" "setting: true
" 0
spath_case singular "secret-notes.md" "# notes about secret handling
" 0
# Suffix evasion (Nice round): a trailing suffix after the secret
# extension still refuses (innocuous content — only the name gate can
# block); a legit dotted name without '.key.' substring passes.
spath_case p62bak "server.pem.bak" "innocuous backup bytes
" 0
spath_case p12bak "wallet.p12.bak" "innocuous backup bytes
" 0
spath_case keynote "notes.keynote" "presentation notes, innocuous
" 0
# Quoted-path bypass fix (S1 fix): -z NUL parsing sees through
# C-quoted non-ASCII and newline-bearing names plain --name-only hid.
spath_case utf8dir "tést/.env" "PLAIN=innocuous-value
" 21
spath_case nlname "$(printf 'evil\nname/.env')" "PLAIN=innocuous-value
" 21
# .envrc / .env-* coverage; templates still allowed.
spath_case envrc ".envrc" "PLAIN=innocuous-value
" 0
spath_case envprod ".env-prod" "PLAIN=innocuous-value
" 0
spath_case envsample ".env.sample" "SAMPLE=placeholder
" 0
# Public-key + prefix-rule carve-outs.
spath_case pubkey "id_rsa.pub" "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC0exampleonly
" 0
spath_case testkey "testdata/test.key" "not-a-real-key-body
" 21
spath_case mycred "mycredentials-backup.txt" "backup notes, innocuous
" 0
# Content scanner still covers secret material under innocuous names:
# PEM header inside a .txt blocks via scanner 1 (not the name gate).
R="$(mkrepo txtpem opencode/t-txtpem)"
printf -- '-----BEGIN PRIVATE KEY-----\nZm9v\n-----END PRIVATE KEY-----\n' >"$R/notes.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-txtpem t-txtpem "build(t-txtpem): sabo dispatch" 2>"$TMP/txtpem.err")" && rc=0 || rc=$?
check "txtpem-scanner1-rc21" "$rc" "21"
check "txtpem-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
grep -qF "BLOCKED credential scan (check-brief-secrets.sh" "$TMP/txtpem.err" && ok "txtpem-blocked-by-scanner1" || bad "txtpem-blocked-by-scanner1"
# Deletions are not gated: removing a tracked .env (committed directly,
# bypassing the wrapper) deletes cleanly through the wrapper.
R="$(mkrepo delenv opencode/t-delenv)"
printf 'SEED=direct-commit\n' >"$R/.env"
git -C "$R" add .env && git -C "$R" commit -qm "seed env directly" >/dev/null 2>&1
rm -f "$R/.env"
out="$(scripted_commit_push "$R" opencode/t-delenv t-delenv "build(t-delenv): sabo dispatch" 2>"$TMP/delenv.err")" && rc=0 || rc=$?
check "delenv-rc0" "$rc" "0"
if git --git-dir="$TMP/delenv.git" cat-file -e "refs/heads/opencode/t-delenv:.env" 2>/dev/null; then bad "delenv-removed-at-tip"; else ok "delenv-removed-at-tip"; fi

# Added-lines scan (audit-fixes S1): A2 scenario — a comment-only change
# next to a credential-assignment line commits (context lines unscanned);
# a real token on an ADDED line still refuses rc21.
R="$(mkrepo a2scan opencode/t-a2scan)"
printf 'def login(request):\n    password = request.form["password"]\n    return check(password)\n' >"$R/auth.py"
git -C "$R" add auth.py && git -C "$R" commit -qm "seed auth" >/dev/null 2>&1
git -C "$R" push -q origin HEAD:opencode/t-a2scan >/dev/null 2>&1 || true
sed -i 's/^    return/    # validate the form\n    return/' "$R/auth.py"
out="$(scripted_commit_push "$R" opencode/t-a2scan t-a2scan "build(t-a2scan): sabo dispatch" 2>"$TMP/a2scan.err")" && rc=0 || rc=$?
check "a2scan-comment-only-rc0" "$rc" "0"
check "a2scan-pushed" "$(git --git-dir="$TMP/a2scan.git" rev-parse refs/heads/opencode/t-a2scan 2>/dev/null)" "$out"
R="$(mkrepo addtok opencode/t-addtok)"
_faketok="$(printf '%s' 'ghp_' 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789')"
printf 'token = "%s"\n' "$_faketok" >"$R/leak.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-addtok t-addtok "build(t-addtok): sabo dispatch" 2>"$TMP/addtok.err")" && rc=0 || rc=$?
check "addtok-rc21" "$rc" "21"
check "addtok-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
if git -C "$R" diff --cached --quiet; then ok "addtok-unstaged"; else bad "addtok-unstaged"; fi

# Exceptions from BASE REF honored; worktree-only row does NOT exempt.
# Base repo carries scripts/secret-exceptions.tsv on main (committed
# directly); scanner 1 reads the base copy via git show.
R="$(mkrepo excbase opencode/t-excbase)"
mkdir -p "$R/scripts"
printf 'password_assignment\tauth.py\tfixture exception\t1700000000\n' >"$R/scripts/secret-exceptions.tsv"
git -C "$R" add scripts/secret-exceptions.tsv && git -C "$R" commit -qm "seed exceptions" >/dev/null 2>&1
git -C "$R" push -q origin HEAD:main >/dev/null 2>&1 || true
git -C "$R" config "branch.opencode/t-excbase.opencodeBase" main
git -C "$R" checkout -q opencode/t-excbase 2>/dev/null || true
printf 'password = "abc123xyz9"\n' >"$R/auth.py"
out="$(scripted_commit_push "$R" opencode/t-excbase t-excbase "build(t-excbase): sabo dispatch" 2>"$TMP/excbase.err")" && rc=0 || rc=$?
check "excbase-honored-rc0" "$rc" "0"
grep -qF "WARN: excepted hit" "$TMP/excbase.err" && ok "excbase-warn-relayed" || bad "excbase-warn-relayed"
R="$(mkrepo excwork opencode/t-excwork)"
mkdir -p "$R/scripts"
printf 'password_assignment\tauth.py\tworktree-only exception attempt\t1700000000\n' >"$R/scripts/secret-exceptions.tsv"
printf 'password = "abc123xyz9"\n' >"$R/auth.py"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-excwork t-excwork "build(t-excwork): sabo dispatch" 2>"$TMP/excwork.err")" && rc=0 || rc=$?
check "excwork-only-rc21" "$rc" "21"
check "excwork-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"

# Hunk-bypass regression (S1 fix MUST1): an added CONTENT line starting
# '++ ' (diff line '+++ ...') must not be mistaken for a +++ file
# header — the secret on that line refuses rc21.
R="$(mkrepo hunkbypass opencode/t-hunk)"
printf 'seed\n' >"$R/notes.txt"
git -C "$R" add notes.txt && git -C "$R" commit -qm seed >/dev/null 2>&1
_faketok2="$(printf '%s' 'ghp_' 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789')"
printf '++ token = "%s"\n' "$_faketok2" >>"$R/notes.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-hunk t-hunk "build(t-hunk): sabo dispatch" 2>"$TMP/hunk.err")" && rc=0 || rc=$?
check "hunkbypass-rc21" "$rc" "21"
check "hunkbypass-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
if git -C "$R" diff --cached --quiet; then ok "hunkbypass-unstaged"; else bad "hunkbypass-unstaged"; fi

# Multi-file hunk reset (S1 fix MUST): file1 harmless + file2 secret,
# base exception scoped to file1 ONLY -> rc21 HIT labeled file2 (the
# pre-fix parser attributed file2 lines to file1 and the exception
# swallowed the hit). Base carries the exceptions row (direct commit).
R="$(mkrepo multifile opencode/t-mfile)"
mkdir -p "$R/scripts"
printf 'password_assignment\ta.py\tfixture exception\t1700000000\n' >"$R/scripts/secret-exceptions.tsv"
git -C "$R" add scripts/secret-exceptions.tsv && git -C "$R" commit -qm "seed exceptions" >/dev/null 2>&1
git -C "$R" push -q origin HEAD:main >/dev/null 2>&1 || true
git -C "$R" config "branch.opencode/t-mfile.opencodeBase" main
printf 'x = "innocuous"\n' >"$R/a.py"
_faketok3="$(printf '%s' 'ghp_' 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789')"
printf 'token = "%s"\n' "$_faketok3" >"$R/b.py"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-mfile t-mfile "build(t-mfile): sabo dispatch" 2>"$TMP/mfile.err")" && rc=0 || rc=$?
check "mfile-rc21" "$rc" "21"
check "mfile-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
grep -qF "HIT: b.py" "$TMP/mfile.err" && ok "mfile-hit-labeled-b" || bad "mfile-hit-labeled-b"
# Deletion-only first file + secret second file -> rc21 HIT on second
# (pre-fix parser never left hunk state and never scanned file 2).
R="$(mkrepo delfirst opencode/t-delfirst)"
printf 'seed\n' >"$R/aaa-old.txt"
git -C "$R" add aaa-old.txt && git -C "$R" commit -qm "seed old" >/dev/null 2>&1
git -C "$R" push -q origin HEAD:opencode/t-delfirst >/dev/null 2>&1 || true
rm -f "$R/aaa-old.txt"
printf 'token = "%s"\n' "$_faketok3" >"$R/zzz-secret.py"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-delfirst t-delfirst "build(t-delfirst): sabo dispatch" 2>"$TMP/delfirst.err")" && rc=0 || rc=$?
check "delfirst-rc21" "$rc" "21"
check "delfirst-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
grep -qF "HIT: zzz-secret.py" "$TMP/delfirst.err" && ok "delfirst-hit-labeled-second" || bad "delfirst-hit-labeled-second"
# Multi-file clean: two innocent files both land.
R="$(mkrepo multiclean opencode/t-mclean)"
printf 'one = 1\n' >"$R/one.py"
printf 'two = 2\n' >"$R/two.py"
out="$(scripted_commit_push "$R" opencode/t-mclean t-mclean "build(t-mclean): sabo dispatch" 2>"$TMP/mclean.err")" && rc=0 || rc=$?
check "multiclean-rc0" "$rc" "0"
check "multiclean-tip-has-both" "$(git --git-dir="$TMP/multiclean.git" ls-tree --name-only refs/heads/opencode/t-mclean | grep -cE '^(one|two)\.py$')" "2"

# Absent gitleaks -> rc24, unstaged, no commit (S1 required scanner 2).
NOGL="$TMP/nogl-bin"; mkdir -p "$NOGL"
for _tool in bash git mktemp rm cat cut grep sed awk date dirname basename tr sort head tail env sha256sum; do
  ln -s "$(command -v "$_tool")" "$NOGL/$_tool" 2>/dev/null || true
done
R="$(mkrepo nogl opencode/t-nogl)"
printf 'innocent\n' >>"$R/file.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(PATH="$NOGL" scripted_commit_push "$R" opencode/t-nogl t-nogl "build(t-nogl): sabo dispatch" 2>"$TMP/nogl.err")" && rc=0 || rc=$?
check "nogl-rc24" "$rc" "24"
check "nogl-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
grep -qF "gitleaks not on PATH" "$TMP/nogl.err" && ok "nogl-named" || bad "nogl-named"
if git -C "$R" diff --cached --quiet; then ok "nogl-unstaged"; else bad "nogl-unstaged"; fi

# Junk-path refusal + guards (audit-fixes S4/E3): NEW junk paths refuse
# rc21 BLOCKED-JUNK-PATH; tracked junk modifications pass; count/size
# guards trip rc21, non-numeric guard config rc24 staged-left.
spath_case junkcov "coverage/lcov.info" "innocuous coverage bytes
" 0
R="$(mkrepo junkmod opencode/t-junkmod)"
mkdir -p "$R/coverage"
printf 'base coverage\n' >"$R/coverage/x.txt"
git -C "$R" add coverage/x.txt && git -C "$R" commit -qm "seed tracked coverage" >/dev/null 2>&1
printf 'modified coverage\n' >>"$R/coverage/x.txt"
out="$(scripted_commit_push "$R" opencode/t-junkmod t-junkmod "build(t-junkmod): sabo dispatch" 2>"$TMP/junkmod.err")" && rc=0 || rc=$?
check "junkmod-tracked-modified-rc0" "$rc" "0"
spath_case junklocal "local-config.json" '{"setting": true}
' 0
spath_case junkdist "sub/dist/app.js" "innocuous js
" 0
R="$(mkrepo manyfiles opencode/t-many)"
for _i in $(seq -w 1 51); do printf 'x\n' >"$R/f$_i.txt"; done
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-many t-many "build(t-many): sabo dispatch" 2>"$TMP/many.err")" && rc=0 || rc=$?
check "manyfiles-rc0-warned" "$rc" "0"
check "manyfiles-committed" "$(git --git-dir="$TMP/manyfiles.git" rev-parse refs/heads/opencode/t-many 2>/dev/null)" "$(git -C "$R" rev-parse HEAD)"
grep -qF "WARN: new-files=51 > COMMIT_MAX_NEW_FILES=50" "$TMP/many.err" && ok "manyfiles-count-warned" || bad "manyfiles-count-warned"
# Guard thresholds live in the PLATFORM conf beside the sourced
# script (S4 fix): fixture-root copies of scripted-commit.sh +
# conf-lib.sh + check-brief-secrets.sh, sourced in a subshell so
# SCRIPTED_COMMIT_ROOT points at the fixture root.
make_guard_root() { # <dir> <conf-lines...>: fixture platform root copy
  local _root="$1"; shift
  mkdir -p "$_root/scripts"
  cp "$HERE/scripted-commit.sh" "$HERE/conf-lib.sh" "$HERE/check-brief-secrets.sh" "$_root/scripts/"
  printf '%s\n' "$@" >"$_root/scripts/workspace.conf"
}
R="$(mkrepo difflines opencode/t-dlines)"
printf 'l1\nl2\nl3\nl4\nl5\nl6\n' >"$R/big.txt"
make_guard_root "$TMP/guardroot5" '# COMMIT_MAX_DIFF_LINES=5'
head_before="$(git -C "$R" rev-parse HEAD)"
out="$( ( . "$TMP/guardroot5/scripts/scripted-commit.sh"; scripted_commit_push "$R" opencode/t-dlines t-dlines "build(t-dlines): sabo dispatch" ) 2>"$TMP/dlines.err")" && rc=0 || rc=$?
check "dlines-rc0-warned" "$rc" "0"
check "dlines-committed" "$(git --git-dir="$TMP/difflines.git" rev-parse refs/heads/opencode/t-dlines 2>/dev/null)" "$(git -C "$R" rev-parse HEAD)"
grep -qF "WARN: diff-lines=" "$TMP/dlines.err" && ok "dlines-warned" || bad "dlines-warned"
printf 'more\n' >>"$R/big.txt"
make_guard_root "$TMP/guardroot0" '# COMMIT_MAX_DIFF_LINES=0'
out="$( ( . "$TMP/guardroot0/scripts/scripted-commit.sh"; scripted_commit_push "$R" opencode/t-dlines t-dlines "build(t-dlines): sabo dispatch" ) 2>"$TMP/dlines0.err")" && rc=0 || rc=$?
check "dlines-disabled-rc0" "$rc" "0"
make_guard_root "$TMP/guardrootbad" '# COMMIT_MAX_DIFF_LINES=abc'
R="$(mkrepo badguard opencode/t-badguard)"
printf 'innocent\n' >"$R/innocent.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$( ( . "$TMP/guardrootbad/scripts/scripted-commit.sh"; scripted_commit_push "$R" opencode/t-badguard t-badguard "build(t-badguard): sabo dispatch" ) 2>"$TMP/badguard.err")" && rc=0 || rc=$?
check "badguard-rc24" "$rc" "24"
check "badguard-no-commit" "$(git -C "$R" rev-parse HEAD)" "$head_before"
grep -qF "COMMIT_MAX_DIFF_LINES must be a non-negative integer" "$TMP/badguard.err" && ok "badguard-named" || bad "badguard-named"
if git -C "$R" diff --cached --quiet; then bad "badguard-staged-left-staged"; else ok "badguard-staged-left-staged"; fi
# Trusted-source regression: target-repo conf self-disable is IGNORED
# (platform default 50 governs; 55 new files still refuse rc21).
R="$(mkrepo selfdisable opencode/t-selfdisable)"
mkdir -p "$R/scripts"
printf '# COMMIT_MAX_NEW_FILES=0\n' >"$R/scripts/workspace.conf"
for _i in $(seq -w 1 55); do printf 'x\n' >"$R/s$_i.txt"; done
head_before="$(git -C "$R" rev-parse HEAD)"
out="$(scripted_commit_push "$R" opencode/t-selfdisable t-selfdisable "build(t-selfdisable): sabo dispatch" 2>"$TMP/selfdisable.err")" && rc=0 || rc=$?
check "selfdisable-rc0-warned" "$rc" "0"
grep -qE "WARN: new-files=[0-9]+ > COMMIT_MAX_NEW_FILES=50" "$TMP/selfdisable.err" && ok "selfdisable-warned" || bad "selfdisable-warned"
# Platform limit enforced on a child repo with no conf of its own:
# fixture platform conf COMMIT_MAX_NEW_FILES=1 + 2 new files -> rc21.
make_guard_root "$TMP/guardroot1" '# COMMIT_MAX_NEW_FILES=1'
R="$(mkrepo childlimit opencode/t-childlimit)"
printf 'a\n' >"$R/one.txt"; printf 'b\n' >"$R/two.txt"
head_before="$(git -C "$R" rev-parse HEAD)"
out="$( ( . "$TMP/guardroot1/scripts/scripted-commit.sh"; scripted_commit_push "$R" opencode/t-childlimit t-childlimit "build(t-childlimit): sabo dispatch" ) 2>"$TMP/childlimit.err")" && rc=0 || rc=$?
check "childlimit-rc0-warned" "$rc" "0"
grep -qF "WARN: new-files=2 > COMMIT_MAX_NEW_FILES=1" "$TMP/childlimit.err" && ok "childlimit-warned" || bad "childlimit-warned"

# v1 step 2 C3 relax: remaining junk segments still refuse; scaffold
# paths commit; lockfile lines exempt from the diff-line count.
spath_case junknm "node_modules/pkg/index.js" "innocuous js
" 21
spath_case junkpyc "__pycache__/m.pyc" "innocuous bytes
" 21
spath_case junkds ".DS_Store" "innocuous bytes
" 21
spath_case secretsts "src/lib/secrets.ts" "innocuous source
" 0
spath_case buildpage "src/app/build/page.tsx" "innocuous source
" 0
R="$(mkrepo lockfile opencode/t-lockfile)"
seq 1 6000 | sed 's/^/lock-line-/' >"$R/package-lock.json"
printf 'a\n' >"$R/small.txt"
make_guard_root "$TMP/guardrootlock" '# COMMIT_MAX_DIFF_LINES=5'
out="$( ( . "$TMP/guardrootlock/scripts/scripted-commit.sh"; scripted_commit_push "$R" opencode/t-lockfile t-lockfile "build(t-lockfile): sabo dispatch" ) 2>"$TMP/lockfile.err")" && rc=0 || rc=$?
check "lockfile-exempt-rc0" "$rc" "0"
if grep -qF "WARN: diff-lines=" "$TMP/lockfile.err"; then bad "lockfile-exempt-no-warn"; else ok "lockfile-exempt-no-warn"; fi
check "lockfile-pushed" "$(git --git-dir="$TMP/lockfile.git" rev-parse refs/heads/opencode/t-lockfile 2>/dev/null)" "$(git -C "$R" rev-parse HEAD)"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
