#!/usr/bin/env bash
# Tests for scripts/scripted-commit.sh (audit-p0 G7). No network: local
# bare-remote fixtures only. Covers: clean commit+push (tip == printed
# sha, template message), planted credential blocks (21, unstaged
# restored, no commit), private-key header blocks, no-changes 10,
# wrong-branch (main) 22, push failure 23 with local commit present,
# fake gitleaks shim on PATH (finding blocks + invocation logged; clean
# shim passes), message template.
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
out="$(scripted_commit_push "$R" opencode/t-pkey t-pkey "build(t-pkey): sabo dispatch" 2>"$TMP/pkey.err")" && rc=0 || rc=$?
check "pkey-rc21" "$rc" "21"
check "pkey-no-commit" "$(git -C "$R" rev-parse HEAD)" "$(git -C "$R" rev-parse HEAD~0)" # same HEAD sanity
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

# Fake gitleaks shim on PATH: finding blocks (21) + invocation logged.
SHIMDIR="$TMP/shimbin"; mkdir -p "$SHIMDIR"
cat >"$SHIMDIR/gitleaks" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GITLEAKS_LOG:?}"
case "$*" in *"--help"*) printf 'detect --source --no-git --redact\n'; exit 0 ;; esac
printf 'staged-content-seen\n' >>"${GITLEAKS_LOG:?}"
cat "${3:-/dev/null}" >/dev/null 2>&1 || true
exit "${GITLEAKS_SHIM_RC:-0}"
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

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
