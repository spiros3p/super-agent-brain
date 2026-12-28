#!/usr/bin/env bash
# Offline tests for scripts/check-residue.sh: fixture git trees in tmp only
# (tracked-file basis via git ls-files; untracked files ignored). Zero network.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-residue.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}
has() { # <name> <haystack-file> <needle>
  if grep -qF -- "$3" "$2"; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s (missing: %s)\n' "$1" "$3"; fi
}

# make_fixture <dir>: fresh git repo with a clean in-scope production file.
make_fixture() {
  local dir="$1"
  mkdir -p "$dir/scripts" "$dir/docs" "$dir/.agents/skills/demo"
  git init -q "$dir"
  printf '#!/usr/bin/env bash\necho clean\n' >"$dir/scripts/clean.sh"
  printf '# Clean docs\nNo residue here.\n' >"$dir/NOTES.md"
  printf '# Skill\nClean.\n' >"$dir/.agents/skills/demo/SKILL.md"
  git -C "$dir" add -A
}

run_check() { # <root> [args...]; sets rc, writes $TMP/out $TMP/err
  local root="$1"; shift
  rc=0
  bash "$CHECK" --root "$root" "$@" >"$TMP/out" 2>"$TMP/err" || rc=$?
}

# 1. Clean fixture passes.
FIX="$TMP/clean"; make_fixture "$FIX"
run_check "$FIX"
check "clean-exit" "$rc" "0"
has "clean-ok" "$TMP/out" "check-residue: OK"

# 2. R1 internal-host (docker-internal search host) fails naming rule+file.
FIX="$TMP/r1host"; make_fixture "$FIX"
printf 'export SEARXNG_URL=http://searxng:8080\n' >"$FIX/scripts/bad.sh"
git -C "$FIX" add -A
run_check "$FIX"
check "r1-host-exit" "$rc" "1"
has "r1-host-rule" "$TMP/out" "R1-internal-host"
has "r1-host-file" "$TMP/out" "scripts/bad.sh:1"

# 3. R1 internal-host (tailscale-suffix hostname) fails.
FIX="$TMP/r1ts"; make_fixture "$FIX"
printf '# Docs\nHost: myhost.tail1234.ts.net\n' >"$FIX/docs/bad.md"
git -C "$FIX" add -A
run_check "$FIX"
check "r1-ts-exit" "$rc" "1"
has "r1-ts-rule" "$TMP/out" "R1-internal-host"
has "r1-ts-file" "$TMP/out" "docs/bad.md:2"

# 4. R2 hard-coded dsh path fails.
FIX="$TMP/r2"; make_fixture "$FIX"
printf 'DSH_BIN=/usr/local/bin/dsh\n' >"$FIX/scripts/bad2.sh"
git -C "$FIX" add -A
run_check "$FIX"
check "r2-exit" "$rc" "1"
has "r2-rule" "$TMP/out" "R2-hard-coded-dsh-path"
has "r2-file" "$TMP/out" "scripts/bad2.sh:1"

# 5. R3 passwordless privilege escalation fails.
FIX="$TMP/r3"; make_fixture "$FIX"
printf 'sudo -n supervisorctl stop opencode-web\n' >"$FIX/scripts/bad3.sh"
git -C "$FIX" add -A
run_check "$FIX"
check "r3-exit" "$rc" "1"
has "r3-rule" "$TMP/out" "R3-passwordless-privilege-escalation"
has "r3-file" "$TMP/out" "scripts/bad3.sh:1"

# 5b. R3 in scripts/workspace.conf fails (template is in residue scope).
FIX="$TMP/r3conf"; make_fixture "$FIX"
printf '# SUPERVISOR_CMD=sudo -n supervisorctl\n' >"$FIX/scripts/workspace.conf"
git -C "$FIX" add -A
run_check "$FIX"
check "r3-conf-exit" "$rc" "1"
has "r3-conf-rule" "$TMP/out" "R3-passwordless-privilege-escalation"
has "r3-conf-file" "$TMP/out" "scripts/workspace.conf:1"

# 6. R4 placeholder fails.
FIX="$TMP/r4"; make_fixture "$FIX"
printf '# Title\nValue: [FILL: something]\n' >"$FIX/BAD.md"
git -C "$FIX" add -A
run_check "$FIX"
check "r4-exit" "$rc" "1"
has "r4-rule" "$TMP/out" "R4-placeholder"
has "r4-file" "$TMP/out" "BAD.md:2"

# 6b. R4 in a non-AGENTS.md file is not covered by the AGENTS.md allowlist.
FIX="$TMP/r4b"; make_fixture "$FIX"
printf 'You platform orchestrator for **[FILL: platform name]**.\n' >"$FIX/OTHER.md"
git -C "$FIX" add -A
run_check "$FIX"
check "r4-other-agents-exit" "$rc" "1"
has "r4-other-agents-file" "$TMP/out" "OTHER.md:1"

# 7. Allowlisted AGENTS.md platform-name line passes (exact full line).
FIX="$TMP/allow"; make_fixture "$FIX"
# shellcheck disable=SC2016 # literal backticks are part of the exact line
printf 'You platform orchestrator for **[FILL: platform name]**. Brain = markdown. Seats/models: `ROUTING.md` §Seats (Harnesses); configure during `SETUP.md`, swap anytime.\n' >"$FIX/AGENTS.md"
git -C "$FIX" add -A
run_check "$FIX"
check "allowlisted-exit" "$rc" "0"

# 8. Untracked files are ignored (git ls-files basis).
FIX="$TMP/untracked"; make_fixture "$FIX"
printf 'export SEARXNG_URL=http://searxng:8080\n[FILL: untracked]\n' >"$FIX/scripts/untracked-bad.sh"
run_check "$FIX"
check "untracked-ignored-exit" "$rc" "0"

# 9. Excluded paths pass: CHANGELOG, templates/, IDEAS/raw/, tests.
FIX="$TMP/excluded"; make_fixture "$FIX"
printf '# Changelog\nsearxng:8080 [FILL: old]\n' >"$FIX/CHANGELOG.md"
mkdir -p "$FIX/templates" "$FIX/IDEAS/raw"
printf 'searxng:8080 [FILL: tpl]\n' >"$FIX/templates/tpl.md"
printf 'searxng:8080 [FILL: raw]\n' >"$FIX/IDEAS/raw/raw.md"
printf 'searxng:8080\n' >"$FIX/scripts/bad.test.sh"
git -C "$FIX" add -A
run_check "$FIX"
check "excluded-exit" "$rc" "0"

# 10. Empty scan -> exit 2 (repo with only excluded tracked files).
FIX="$TMP/empty"; mkdir -p "$FIX"; git init -q "$FIX"
printf '# Changelog only\n' >"$FIX/CHANGELOG.md"
git -C "$FIX" add -A
run_check "$FIX"
check "empty-scan-exit" "$rc" "2"

# 11. Usage errors -> exit 2.
rc=0; bash "$CHECK" --bogus >"$TMP/out" 2>"$TMP/err" || rc=$?
check "unknown-arg-exit" "$rc" "2"
rc=0; bash "$CHECK" --root "$TMP/no-such-dir" >"$TMP/out" 2>"$TMP/err" || rc=$?
check "missing-root-exit" "$rc" "2"
rc=0; bash "$CHECK" --root >"$TMP/out" 2>"$TMP/err" || rc=$?
check "root-needs-value-exit" "$rc" "2"

# 12a. Root *.md (RUNBOOKS.md) and .agents/tools/*.md in scope: placeholder + host FAIL.
FIX="$TMP/scope-runbooks"; make_fixture "$FIX"
printf '# RB\n[FILL: compose path]\n' >"$FIX/RUNBOOKS.md"
git -C "$FIX" add -A
run_check "$FIX"
check "scope-runbooks-exit" "$rc" "1"
has "scope-runbooks-rule" "$TMP/out" "R4-placeholder RUNBOOKS.md:2"

FIX="$TMP/scope-tools"; make_fixture "$FIX"
mkdir -p "$FIX/.agents/tools"
printf 'URL http://searxng:8080\n' >"$FIX/.agents/tools/INTEGRATIONS.md"
git -C "$FIX" add -A
run_check "$FIX"
check "scope-searxng-exit" "$rc" "1"
has "scope-searxng-rule" "$TMP/out" "R1-internal-host .agents/tools/INTEGRATIONS.md:1"

# 12b. INIT.md allowlisted Children line passes; other INIT fill FAILs.
FIX="$TMP/allow-init"; make_fixture "$FIX"
# shellcheck disable=SC2016 # literal backticks are the exact epic-tip line
printf 'Children: [FILL: populated during `SETUP.md` from `PLATFORM.md` §Service index and `scripts/workspace.conf`].\n' >"$FIX/INIT.md"
git -C "$FIX" add -A
run_check "$FIX"
check "allow-init-exit" "$rc" "0"

FIX="$TMP/init-other"; make_fixture "$FIX"
printf '[FILL: something else]\n' >"$FIX/INIT.md"
git -C "$FIX" add -A
run_check "$FIX"
check "init-other-exit" "$rc" "1"
has "init-other-file" "$TMP/out" "R4-placeholder INIT.md:1"

# 12b-negative. Allowlisted INIT.md line plus a same-line extra marker FAILs
# (exact-line equality, not substring; probed bug rc was 0).
FIX="$TMP/init-extra"; make_fixture "$FIX"
# shellcheck disable=SC2016 # literal backticks are part of the exact line
printf 'Children: [FILL: populated during `SETUP.md` from `PLATFORM.md` §Service index and `scripts/workspace.conf`]. extra [FILL: x]\n' >"$FIX/INIT.md"
git -C "$FIX" add -A
run_check "$FIX"
check "init-same-line-extra-exit" "$rc" "1"
has "init-same-line-extra-file" "$TMP/out" "R4-placeholder INIT.md:1"

# 12c. Guidance lines are lint-clean (R4 FILL-only; doctor counts them).
FIX="$TMP/guidance-clean"; make_fixture "$FIX"
printf '# Biz\n(populate during SETUP.md: fill at setup)\n' >"$FIX/GUIDE.md"
git -C "$FIX" add -A
run_check "$FIX"
check "guidance-lint-clean-exit" "$rc" "0"

# 12. Real repo passes (tracked production files; checker included once committed).
run_check "$HERE/.."
check "real-repo-exit" "$rc" "0"

printf '\npass=%s fail=%s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
