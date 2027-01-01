#!/usr/bin/env bash
# Offline tests for scripts/doctor.sh: PATH-shim fake binaries only
# (no real dsh/opencode, no network). Fixture roots + workspace.conf variants.
# Run: bash scripts/doctor.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export ROLE_SCOPE_ALLOW_TESTS=1 # sonnet-audit-2 P2-1: env-hook seams (GH_AGENT_BIN/GH_BIN/GH_AGENT) honored only under this flag
DOCTOR="$HERE/doctor.sh"
REAL_BASH="$(type -P bash)"
REAL_PYTHON="$(type -P python3)"

TMP="$(mktemp -d /tmp/doctor-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS + 1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }

# --- Minimal bin dir: coreutils symlinks + fake harness binaries. ---
# Restricted PATH (no /usr/bin) makes binary absence controllable.
make_bin() { # <dir> [omit-binary ...]
  local dir="$1"; shift
  mkdir -p "$dir"
  local tool src skip b
  for tool in bash env awk basename cat chmod cp dirname grep head ls mkdir rm sed sort stat tail tr wc flock pgrep; do
    skip=0
    for o in "$@"; do [ "$o" = "$tool" ] && skip=1; done
    [ "$skip" -eq 1 ] && continue
    src="$(type -P "$tool" || true)"
    if [ -n "$src" ] && [ -e "$src" ]; then ln -s "$src" "$dir/$tool"; fi
  done
  for b in dsh opencode git jq rg shellcheck python3 gh supervisorctl setsid gitleaks curl timeout; do
    skip=0
    for o in "$@"; do [ "$o" = "$b" ] && skip=1; done
    [ "$skip" -eq 1 ] && continue
    case "$b" in
      git)
        cat >"$dir/git" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    --version) echo "git version 2.40.0"; exit 0 ;;
    user.name)
      if [ "${FAKE_GIT_NAME+x}" = x ]; then printf '%s\n' "$FAKE_GIT_NAME"; else echo "Test User"; fi
      exit 0 ;;
    user.email)
      if [ "${FAKE_GIT_EMAIL+x}" = x ]; then printf '%s\n' "$FAKE_GIT_EMAIL"; else echo "test@example.invalid"; fi
      exit 0 ;;
    remote)
      printf '%s\n' "${FAKE_GIT_REMOTE:-}"
      exit 0 ;;
    core.hooksPath)
      if [ "${FAKE_HOOKS_PATH+x}" = x ]; then printf '%s\n' "$FAKE_HOOKS_PATH"; fi
      exit 0 ;;
  esac
done
exit 0
EOF
        ;;
      dsh) printf '#!/usr/bin/env bash\necho "dsh 1.2.3"\n' >"$dir/dsh" ;;
      opencode)
        cat >"$dir/opencode" <<'OCSTUB'
#!/usr/bin/env bash
case "$*" in
  *run*--help*)
    if [ "${FAKE_OPENCODE_NO_STANDALONE:-0}" = "1" ]; then
      echo "opencode run [flags]"
      echo "  --model, -m string   Model to use"
    else
      echo "opencode run [flags]"
      echo "  --standalone  Run with a private server instead of the background service"
    fi
    exit 0 ;;
esac
echo "${FAKE_OPENCODE_VERSION:-opencode 4.5.6}"
OCSTUB
        ;;
      jq) printf '#!/usr/bin/env bash\necho "jq-1.7.1"\n' >"$dir/jq" ;;
      rg) printf '#!/usr/bin/env bash\necho "ripgrep 14.0.0"\n' >"$dir/rg" ;;
      shellcheck) printf '#!/usr/bin/env bash\necho "ShellCheck - shell script analysis tool"\necho "ShellCheck version: 0.9.0"\n' >"$dir/shellcheck" ;;
      python3) _py="$(type -P python3 || true)"; if [ -n "$_py" ]; then printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$_py" >"$dir/python3"; else printf '#!/usr/bin/env bash\necho "Python 3.12.0"\n' >"$dir/python3"; fi ;;
      gh) cat >"$dir/gh" <<'GHSTUB'
#!/usr/bin/env bash
case "$*" in
  *api*repos/*/rulesets*) printf '%s' "${FAKE_RULESETS_JSON:-[]}"; exit 0 ;;
  *api*repos/*) printf '%s\n' "${FAKE_DEFAULT_BRANCH:-main}"; exit 0 ;;
esac
echo "gh version 2.0.0"
GHSTUB
        chmod +x "$dir/gh" ;;
      supervisorctl) printf '#!/usr/bin/env bash\necho "supervisorctl 4.2.1"\n' >"$dir/supervisorctl" ;;
      setsid) printf '#!/usr/bin/env bash\necho "setsid (util-linux) 2.41"\n' >"$dir/setsid" ;;
      gitleaks) printf '#!/usr/bin/env bash\necho "gitleaks 8.21.0"\n' >"$dir/gitleaks" ;;
      curl) printf '#!/usr/bin/env bash\necho "curl 8.5.0"\n' >"$dir/curl" ;;
      timeout)
        cat >"$dir/timeout" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "timeout (GNU coreutils) 9.4"; exit 0 ;;
esac
while case "${1:-}" in -*|[0-9]*) true ;; *) false ;; esac; do shift; done
exec "$@"
EOF
        ;;
    esac
    chmod +x "$dir/$b"
  done
}

# --- Fixture root: scripts/, lane files, core executables, preflight stub. ---
make_fixture() { # <dir> <conf-mode: match|mismatch|unset|noslug|missing>
  local dir="$1" mode="$2" s
  mkdir -p "$dir/scripts" "$dir/opencode/models"
  cp "$HERE/conf-lib.sh" "$dir/scripts/conf-lib.sh"
  for s in run-tests.sh doctor.sh sabo check-brief-secrets.sh quota-meter.sh secret-registry.sh; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/scripts/$s"
    chmod +x "$dir/scripts/$s"
  done
  printf '#!/usr/bin/env bash\necho "executor-preflight: PASS: gh auth stub"\nexit 0\n' \
    >"$dir/scripts/executor-preflight.sh"
  chmod +x "$dir/scripts/executor-preflight.sh"
  printf '{}\n' >"$dir/opencode/models/build.json"
  case "$mode" in
    match)
      printf '%s\n' '# WORKSPACE_SLUG=testslug' '# HARNESS_DSH_PIN=1.2.3' \
        '# HARNESS_OPENCODE_PIN=4.5.6' >"$dir/scripts/workspace.conf" ;;
    mismatch)
      printf '%s\n' '# WORKSPACE_SLUG=testslug' '# HARNESS_DSH_PIN=9.9.9' \
        '# HARNESS_OPENCODE_PIN=4.5.6' >"$dir/scripts/workspace.conf" ;;
    unset)
      printf '%s\n' '# WORKSPACE_SLUG=testslug' '# HARNESS_DSH_PIN=' \
        '# HARNESS_OPENCODE_PIN=' >"$dir/scripts/workspace.conf" ;;
    noslug)
      printf '%s\n' '# HARNESS_DSH_PIN=1.2.3' >"$dir/scripts/workspace.conf" ;;
    missing) : ;; # no workspace.conf at all
  esac
}

rc=0
run_doctor() { # <bindir> <fixture> [doctor args...] ; env FAKE_GIT_* honored if set
  local bin="$1" root="$2"; shift 2
  rc=0
  PATH="$bin" DOCTOR_ROOT="$root" "$REAL_BASH" "$DOCTOR" "$@" \
    >"$TMP/out" 2>"$TMP/err" || rc=$?
}

BIN_OK="$TMP/bin-ok"
make_bin "$BIN_OK"

# 1. Clean fixture, pins match: exit 0, pin PASS, routing delegated note.
FIX="$TMP/fix-match"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
eq "clean-exit" "$rc" "0"
has "clean-pin-dsh-pass" "$TMP/out" "harness-pin-dsh"
if grep -qF "PASS" "$TMP/out"; then ok "clean-has-pass"; else bad "clean-has-pass"; fi
has "clean-routing-delegated" "$TMP/out" "run scripts/check-model-routing.sh"
has "clean-binary-dsh" "$TMP/out" "binary-dsh"
has "clean-binary-dsh-version" "$TMP/out" "dsh 1.2.3"
has "clean-binary-shellcheck-version" "$TMP/out" "ShellCheck version: 0.9.0"
lacks "clean-no-fail" "$TMP/out" "FAIL"

# 2. Pin mismatch: exit 1, FAIL naming pin.
FIX="$TMP/fix-mismatch"; make_fixture "$FIX" mismatch
run_doctor "$BIN_OK" "$FIX"
eq "mismatch-exit" "$rc" "1"
has "mismatch-names-pin" "$TMP/out" "HARNESS_DSH_PIN"
has "mismatch-fail" "$TMP/out" "FAIL"

# 3. Pins unset/empty: WARN, not FAIL; exit still 0.
FIX="$TMP/fix-unset"; make_fixture "$FIX" unset
run_doctor "$BIN_OK" "$FIX"
eq "unset-pins-exit" "$rc" "0"
has "unset-pin-warn" "$TMP/out" "WARN"
has "unset-pin-dsh-warn" "$TMP/out" "harness-pin-dsh"

# 4. Missing workspace.conf: exit 1, FAIL workspace-conf.
FIX="$TMP/fix-missing"; make_fixture "$FIX" missing
run_doctor "$BIN_OK" "$FIX"
eq "missing-conf-exit" "$rc" "1"
has "missing-conf-fail" "$TMP/out" "workspace-conf"

# 5. Conf present but WORKSPACE_SLUG missing: exit 1.
FIX="$TMP/fix-noslug"; make_fixture "$FIX" noslug
run_doctor "$BIN_OK" "$FIX"
eq "noslug-exit" "$rc" "1"
has "noslug-fail" "$TMP/out" "WORKSPACE_SLUG"

# 6. Missing binary (rg omitted from shim): exit 1, FAIL names rg.
BIN_NORG="$TMP/bin-norg"; make_bin "$BIN_NORG" rg
FIX="$TMP/fix-match2"; make_fixture "$FIX" match
run_doctor "$BIN_NORG" "$FIX"
eq "missing-rg-exit" "$rc" "1"
has "missing-rg-names" "$TMP/out" "binary-rg"
has "missing-rg-notfound" "$TMP/out" "not found on PATH"

# 7. --json on clean fixture: exit 0 and valid JSON (real python3 passes).
FIX="$TMP/fix-json"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX" --json
eq "json-exit" "$rc" "0"
if "$REAL_PYTHON" -m json.tool "$TMP/out" >/dev/null 2>&1; then
  ok "json-parses"
else
  bad "json-parses"
fi
has "json-summary" "$TMP/out" '"summary"'
has "json-pin-pass" "$TMP/out" '"name":"harness-pin-dsh","status":"PASS"'
has "json-fail-zero" "$TMP/out" '"fail":0'

# 8. --json without jq on PATH: exit 2.
BIN_NOJQ="$TMP/bin-nojq"; make_bin "$BIN_NOJQ" jq
FIX="$TMP/fix-nojq"; make_fixture "$FIX" match
run_doctor "$BIN_NOJQ" "$FIX" --json
eq "json-nojq-exit" "$rc" "2"
has "json-nojq-err" "$TMP/err" "jq"

# 8b. Without --json, missing jq is a named FAIL (exit 1), not exit 2.
run_doctor "$BIN_NOJQ" "$FIX"
eq "human-nojq-exit" "$rc" "1"
has "human-nojq-fail" "$TMP/out" "binary-jq"

# 9. Unknown flag: exit 2.
FIX="$TMP/fix-match3"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX" --bogus
eq "unknown-flag-exit" "$rc" "2"

# 10. --help exits 0.
run_doctor "$BIN_OK" "$FIX" --help
eq "help-exit" "$rc" "0"
has "help-usage" "$TMP/out" "usage: doctor.sh"

# 11. --network reports executor-preflight stub lines as checks.
FIX="$TMP/fix-net"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX" --network
eq "network-exit" "$rc" "0"
has "network-preflight-check" "$TMP/out" "preflight:gh auth stub"

# 12. Git identity missing (empty name): exit 1, FAIL git-user.name.
FIX="$TMP/fix-git"; make_fixture "$FIX" match
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" FAKE_GIT_NAME="" FAKE_GIT_EMAIL="test@example.invalid" \
  "$REAL_BASH" "$DOCTOR" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "git-identity-exit" "$rc" "1"
has "git-identity-fail" "$TMP/out" "git-user.name"

# 12b. Pre-push hook: unset hooksPath WARNs (direct main pushes ungated);
# correctly set PASSes; wrong value FAILs.
FIX="$TMP/fix-hooks"; make_fixture "$FIX" match
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" "$REAL_BASH" "$DOCTOR" >"$TMP/out" 2>"$TMP/err" || rc=$?
has "prepush-unset-warn" "$TMP/out" "prepush-hook"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" FAKE_HOOKS_PATH="$FIX/.githooks" "$REAL_BASH" "$DOCTOR" >"$TMP/out" 2>"$TMP/err" || rc=$?
has "prepush-set-pass" "$TMP/out" "direct main pushes gated locally"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" FAKE_HOOKS_PATH="/somewhere/else" "$REAL_BASH" "$DOCTOR" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "prepush-wrong-exit" "$rc" "1"
has "prepush-wrong-fail" "$TMP/out" "(want $FIX/.githooks)"

# 13. Core script not executable: FAIL naming it.
FIX="$TMP/fix-noexec"; make_fixture "$FIX" match
chmod -x "$FIX/scripts/doctor.sh"
run_doctor "$BIN_OK" "$FIX"
eq "noexec-exit" "$rc" "1"
has "noexec-fail" "$TMP/out" "exec-scripts/doctor.sh"

# 14. No lane files: FAIL opencode-models.
FIX="$TMP/fix-nolanes"; make_fixture "$FIX" match
rm -f "$FIX/opencode/models/build.json"
run_doctor "$BIN_OK" "$FIX"
eq "nolanes-exit" "$rc" "1"
has "nolanes-fail" "$TMP/out" "opencode-models"

# 15. Pin set but binary missing (dsh omitted): harness-pin FAILs naming pin.
BIN_NODSH="$TMP/bin-nodsh"; make_bin "$BIN_NODSH" dsh
FIX="$TMP/fix-pin-missing"; make_fixture "$FIX" match
run_doctor "$BIN_NODSH" "$FIX"
eq "pin-missing-exit" "$rc" "1"
has "pin-missing-check" "$TMP/out" "harness-pin-dsh"
has "pin-missing-names-pin" "$TMP/out" "HARNESS_DSH_PIN=1.2.3 set but dsh missing on PATH"

# 16. --network preflight exits nonzero after PASS line: rc FAILs too (exit 1).
FIX="$TMP/fix-net-rc"; make_fixture "$FIX" match
printf '#!/usr/bin/env bash\necho "executor-preflight: PASS: gh auth stub"\nexit 9\n' \
  >"$FIX/scripts/executor-preflight.sh"
chmod +x "$FIX/scripts/executor-preflight.sh"
run_doctor "$BIN_OK" "$FIX" --network
eq "network-rc-exit" "$rc" "1"
has "network-rc-pass-line-kept" "$TMP/out" "preflight:gh auth stub"
has "network-rc-fail" "$TMP/out" "network-preflight"
has "network-rc-detail" "$TMP/out" "executor-preflight.sh failed (exit 9)"
lacks "network-no-network-claim" "$TMP/out" "executor-preflight.sh --network"

# 27. Placeholders, template state (no slug, no service lines): WARN, file listed.
FIX="$TMP/fix-ph-template"; make_fixture "$FIX" noslug
printf '# Brain\nName: [FILL: platform name]\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^WARN[[:space:]]+placeholders' "$TMP/out"; then ok "ph-template-warn"; else bad "ph-template-warn"; fi
has "ph-template-file" "$TMP/out" "AGENTS.md"

# 28. Placeholders, instantiated via WORKSPACE_SLUG: FAIL, exit 1, files listed.
FIX="$TMP/fix-ph-inst"; make_fixture "$FIX" match
printf '# Brain\nName: [FILL: platform name]\n' >"$FIX/AGENTS.md"
printf '# Other\n[FILL: x] and [FILL: y]\n' >"$FIX/OTHER.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-inst-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+placeholders' "$TMP/out"; then ok "ph-inst-fail"; else bad "ph-inst-fail"; fi
has "ph-inst-file-agents" "$TMP/out" "AGENTS.md"
has "ph-inst-file-other" "$TMP/out" "OTHER.md"

# 29. Placeholders, instantiated via a workspace.conf service line (no slug): FAIL.
FIX="$TMP/fix-ph-svc"; make_fixture "$FIX" noslug
printf '%s\n' 'svc-app|git@github.com:example/svc-app.git' >>"$FIX/scripts/workspace.conf"
printf '# Brain\n[FILL: platform name]\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-svc-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+placeholders' "$TMP/out"; then ok "ph-svc-fail"; else bad "ph-svc-fail"; fi

# 30. Placeholders, filled (instantiated, no markers): PASS, exit 0.
FIX="$TMP/fix-ph-filled"; make_fixture "$FIX" match
printf '# Brain\nName: filled platform\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-filled-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+placeholders' "$TMP/out"; then ok "ph-filled-pass"; else bad "ph-filled-pass"; fi

# 31. Placeholders: CHANGELOG.md markers are excluded from the scan.
FIX="$TMP/fix-ph-changelog"; make_fixture "$FIX" match
printf '# Changelog\n[FILL: old entry]\n' >"$FIX/CHANGELOG.md"
printf '# Brain\nName: filled platform\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-changelog-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+placeholders' "$TMP/out"; then ok "ph-changelog-pass"; else bad "ph-changelog-pass"; fi

# 32. Real-template fixture (shipped workspace.conf verbatim: commented
# template slug super-agent-brain + no services) + AGENTS [FILL]: WARN, not
# FAIL; exit 0 (WARNs allowed).
FIX="$TMP/fix-ph-realtemplate"; make_fixture "$FIX" noslug
cp "$HERE/workspace.conf" "$FIX/scripts/workspace.conf"
printf '# Brain\nName: [FILL: platform name]\n' >"$FIX/AGENTS.md"
# Real tracked conf now pins opencode 2.7.0 (v1 step 5): stub version must match.
export FAKE_OPENCODE_VERSION="opencode 2.7.0"
run_doctor "$BIN_OK" "$FIX"
unset FAKE_OPENCODE_VERSION
eq "ph-realtemplate-exit" "$rc" "0"
if grep -qE '^WARN[[:space:]]+placeholders' "$TMP/out"; then ok "ph-realtemplate-warn"; else bad "ph-realtemplate-warn"; fi
lacks "ph-realtemplate-no-fail-placeholders" "$TMP/out" "FAIL placeholders"

# 33. Root RUNBOOKS.md placeholder, instantiated (testslug): FAIL listing the file.
FIX="$TMP/fix-ph-runbooks"; make_fixture "$FIX" match
printf '# RB\nPath [FILL: compose path]\n' >"$FIX/RUNBOOKS.md"
printf '# Brain\nName: filled platform\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-runbooks-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+placeholders' "$TMP/out"; then ok "ph-runbooks-fail"; else bad "ph-runbooks-fail"; fi
has "ph-runbooks-file" "$TMP/out" "RUNBOOKS.md"

# 34. Guidance lines count as unfilled instantiated: FAIL (no FILL present).
FIX="$TMP/fix-ph-guide-inst"; make_fixture "$FIX" match
printf '# Biz\n(populate during SETUP.md: what does it do?)\n' >"$FIX/BUSINESS.md"
printf '# Brain\nName: filled platform\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-guide-inst-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+placeholders' "$TMP/out"; then ok "ph-guide-inst-fail"; else bad "ph-guide-inst-fail"; fi
has "ph-guide-inst-file" "$TMP/out" "BUSINESS.md"

# 35. Guidance lines on template clone: WARN (count includes guidance only).
FIX="$TMP/fix-ph-guide-template"; make_fixture "$FIX" noslug
cp "$HERE/workspace.conf" "$FIX/scripts/workspace.conf"
printf '# Biz\n(populate during SETUP.md: what does it do?)\n' >"$FIX/BUSINESS.md"
export FAKE_OPENCODE_VERSION="opencode 2.7.0"
run_doctor "$BIN_OK" "$FIX"
unset FAKE_OPENCODE_VERSION
eq "ph-guide-template-exit" "$rc" "0"
if grep -qE '^WARN[[:space:]]+placeholders' "$TMP/out"; then ok "ph-guide-template-warn"; else bad "ph-guide-template-warn"; fi
has "ph-guide-template-file" "$TMP/out" "BUSINESS.md"

# 36. INIT.md excluded from placeholders scan (human-owned): instantiated
# fixture with only an INIT [FILL] line PASSes placeholders, exit 0.
FIX="$TMP/fix-ph-init-excluded"; make_fixture "$FIX" match
printf '# INIT\nChildren: [FILL: populated during SETUP]\n' >"$FIX/INIT.md"
printf '# Brain\nName: filled platform\n' >"$FIX/AGENTS.md"
run_doctor "$BIN_OK" "$FIX"
eq "ph-init-excluded-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+placeholders' "$TMP/out"; then ok "ph-init-excluded-pass"; else bad "ph-init-excluded-pass"; fi

# 37. Secret registry (B1): plaintext without .enc -> WARN naming encrypt.
FIX="$TMP/fix-reg-plain"; make_fixture "$FIX" match
mkdir -p "$FIX/state"; printf '1\tt\ts\n' >"$FIX/state/secrets.tsv"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" OPENCODE_EXEC_STATE="$FIX/state" \
  XDG_CONFIG_HOME="$TMP/xdg-doc" WORKSPACE_SLUG=testslug "$REAL_BASH" "$DOCTOR" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
if grep -qE '^WARN[[:space:]]+secret-registry' "$TMP/out"; then ok "reg-plain-warn"; else bad "reg-plain-warn"; fi
has "reg-plain-names-encrypt" "$TMP/out" "scripts/secret-registry.sh encrypt"

# 38. Secret registry (B1): .enc without keyfile -> WARN key missing; with
#     keyfile -> PASS. No crypto is run by doctor either way.
FIX="$TMP/fix-reg-enc"; make_fixture "$FIX" match
mkdir -p "$FIX/state"; printf 'Salted__fake' >"$FIX/state/secrets.tsv.enc"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" OPENCODE_EXEC_STATE="$FIX/state" \
  XDG_CONFIG_HOME="$TMP/xdg-doc" WORKSPACE_SLUG=testslug "$REAL_BASH" "$DOCTOR" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
if grep -qE '^WARN[[:space:]]+secret-registry' "$TMP/out"; then ok "reg-enc-missing-key-warn"; else bad "reg-enc-missing-key-warn"; fi
has "reg-enc-missing-key-names" "$TMP/out" "keyfile missing"
mkdir -p "$TMP/xdg-doc/testslug"; printf 'doc-key-material\n' >"$TMP/xdg-doc/testslug/registry.key"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" OPENCODE_EXEC_STATE="$FIX/state" \
  XDG_CONFIG_HOME="$TMP/xdg-doc" WORKSPACE_SLUG=testslug "$REAL_BASH" "$DOCTOR" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
if grep -qE '^PASS[[:space:]]+secret-registry' "$TMP/out"; then ok "reg-enc-with-key-pass"; else bad "reg-enc-with-key-pass"; fi

# 39. Secret registry (B1 trap): both plaintext and .enc present -> FAIL
#     naming both files; removing the plaintext restores enc-only PASS.
printf '1\tt\ts\n' >"$FIX/state/secrets.tsv"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" OPENCODE_EXEC_STATE="$FIX/state" \
  XDG_CONFIG_HOME="$TMP/xdg-doc" WORKSPACE_SLUG=testslug "$REAL_BASH" "$DOCTOR" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "reg-both-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+secret-registry' "$TMP/out"; then ok "reg-both-fail"; else bad "reg-both-fail"; fi
has "reg-both-names-plaintext" "$TMP/out" "secrets.tsv and"
has "reg-both-names-enc" "$TMP/out" "secrets.tsv.enc"
rm -f "$FIX/state/secrets.tsv"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" OPENCODE_EXEC_STATE="$FIX/state" \
  XDG_CONFIG_HOME="$TMP/xdg-doc" WORKSPACE_SLUG=testslug "$REAL_BASH" "$DOCTOR" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "reg-enconly-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+secret-registry' "$TMP/out"; then ok "reg-enconly-pass"; else bad "reg-enconly-pass"; fi

# 40. Tiered deps (S3; R2; GLM should): flock/gitleaks absent -> FAIL +
#     exit 1 each; pgrep absent -> WARN exit 0 (free removed entirely);
#     present in clean shim -> PASS lines.
FIX="$TMP/fix-deps-present"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
eq "deps-present-exit" "$rc" "0"
for _db in flock pgrep supervisorctl setsid gitleaks curl; do
  if grep -qE "^PASS[[:space:]]+binary-${_db}([[:space:]]|$)" "$TMP/out"; then ok "deps-present-pass-$_db"; else bad "deps-present-pass-$_db"; fi
done
for _db in flock gitleaks; do
  BIN_NODEP="$TMP/bin-no${_db}"; make_bin "$BIN_NODEP" "$_db"
  FIX="$TMP/fix-dep-no${_db}"; make_fixture "$FIX" match
  run_doctor "$BIN_NODEP" "$FIX"
  eq "dep-${_db}-absent-exit" "$rc" "1"
  if grep -qE "^FAIL[[:space:]]+binary-${_db}([[:space:]]|$)" "$TMP/out"; then ok "dep-${_db}-absent-fail"; else bad "dep-${_db}-absent-fail"; fi
done
BIN_NOPGREP="$TMP/bin-nopgrep"; make_bin "$BIN_NOPGREP" pgrep
FIX="$TMP/fix-dep-nopgrep"; make_fixture "$FIX" match
run_doctor "$BIN_NOPGREP" "$FIX"
eq "dep-pgrep-absent-exit" "$rc" "0"
if grep -qE '^WARN[[:space:]]+binary-pgrep([[:space:]]|$)' "$TMP/out"; then ok "dep-pgrep-absent-warn"; else bad "dep-pgrep-absent-warn"; fi

# 41. Tiered deps (S3; R2; audit-fixes S1): supervisorctl/setsid/curl
#     absent -> WARN (optional), exit still 0, no FAIL (free no longer
#     checked; gitleaks moved to the required FAIL tier above).
BIN_NOOPT="$TMP/bin-noopt"; make_bin "$BIN_NOOPT" supervisorctl setsid curl
FIX="$TMP/fix-deps-noopt"; make_fixture "$FIX" match
run_doctor "$BIN_NOOPT" "$FIX"
eq "deps-optional-absent-exit" "$rc" "0"
for _db in supervisorctl setsid curl; do
  if grep -qE "^WARN[[:space:]]+binary-${_db}([[:space:]]|$)" "$TMP/out"; then ok "deps-optional-warn-$_db"; else bad "deps-optional-warn-$_db"; fi
done
lacks "deps-optional-no-fail" "$TMP/out" "FAIL"

# 43. Timeout tier (GLM should): absent timeout WARNs (optional —
#     run-tests.sh runs unbounded without it; sabo worker timeouts are
#     internal sabo.toml [worker] values); dead EXEC_TIMEOUT_SEC key no
#     longer consulted either way.
BIN_TOUT="$TMP/bin-notimeout"; make_bin "$BIN_TOUT" timeout
FIX="$TMP/fix-timeout-enabled"; make_fixture "$FIX" match
run_doctor "$BIN_TOUT" "$FIX"
eq "timeout-absent-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+binary-timeout" "$TMP/out" && grep -qF "run-tests.sh" "$TMP/out" && grep -qF "sabo worker timeouts are internal" "$TMP/out"; then ok "timeout-absent-warn"; else bad "timeout-absent-warn"; cat "$TMP/out"; fi
lacks "timeout-no-dead-key" "$TMP/out" "EXEC_TIMEOUT_SEC"
printf '# EXEC_TIMEOUT_SEC=0\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_TOUT" "$FIX"
eq "timeout-absent-deadkey-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+binary-timeout" "$TMP/out"; then ok "timeout-absent-deadkey-warn"; else bad "timeout-absent-deadkey-warn"; cat "$TMP/out"; fi

# 42. conf_value_local unit cases:
#     cases (sourced conf-lib): local sibling wins, empty/absent local
#     falls through to tracked, last non-empty wins within a file.
. "$HERE/conf-lib.sh"
mkdir -p "$TMP/cvl"
printf '# EXAMPLE_LOCAL_KEY=tracked-user\n' >"$TMP/cvl/workspace.conf"
printf '# EXAMPLE_LOCAL_KEY=local-user\n' >"$TMP/cvl/workspace.local.conf"
eq "cvl-local-wins" "$(conf_value_local "$TMP/cvl/workspace.conf" EXAMPLE_LOCAL_KEY)" "local-user"
printf '# EXAMPLE_LOCAL_KEY=\n' >"$TMP/cvl/workspace.local.conf"
eq "cvl-empty-local-falls-through" "$(conf_value_local "$TMP/cvl/workspace.conf" EXAMPLE_LOCAL_KEY)" "tracked-user"
rm -f "$TMP/cvl/workspace.local.conf"
eq "cvl-absent-local-falls-through" "$(conf_value_local "$TMP/cvl/workspace.conf" EXAMPLE_LOCAL_KEY)" "tracked-user"
printf '# EXAMPLE_LOCAL_KEY=first-local\n# EXAMPLE_LOCAL_KEY=\n# EXAMPLE_LOCAL_KEY=last-local\n' >"$TMP/cvl/workspace.local.conf"
eq "cvl-last-nonempty-in-local" "$(conf_value_local "$TMP/cvl/workspace.conf" EXAMPLE_LOCAL_KEY)" "last-local"
# 44. Default-branch ruleset (sonnet-audit S6): --network PASSes with a
#     covering active ruleset (gh stub via FAKE_* envs), WARNs when
#     none/unparseable; offline always WARN-skips (checked in §41 area
#     output via the network case below re-run offline).
FIX="$TMP/fix-ruleset"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
if grep -qE "^WARN[[:space:]]+ruleset-default-branch[[:space:]]+skipped offline" "$TMP/out"; then ok "ruleset-offline-warn-skip"; else bad "ruleset-offline-warn-skip"; cat "$TMP/out"; fi
export GH_AGENT_BIN="$BIN_OK/gh" FAKE_GIT_REMOTE="https://github.com/owner/repo.git" FAKE_RULESETS_JSON='[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":[]}}}]'
run_doctor "$BIN_OK" "$FIX" --network
if grep -qE "^WARN[[:space:]]+ruleset-default-branch[[:space:]]+not verified by doctor" "$TMP/out"; then ok "ruleset-network-warn-skip"; else bad "ruleset-network-warn-skip"; cat "$TMP/out"; fi
export FAKE_RULESETS_JSON='[]'
run_doctor "$BIN_OK" "$FIX" --network
eq "ruleset-none-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+ruleset-default-branch" "$TMP/out"; then ok "ruleset-none-warn"; else bad "ruleset-none-warn"; cat "$TMP/out"; fi
export FAKE_RULESETS_JSON='not-json{{'
run_doctor "$BIN_OK" "$FIX" --network
eq "ruleset-unparseable-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+ruleset-default-branch" "$TMP/out"; then ok "ruleset-unparseable-warn"; else bad "ruleset-unparseable-warn"; cat "$TMP/out"; fi

# 46. opencode v2 flag check (v1 step 5, E6): FAIL when
# `opencode run --help` lacks --standalone regardless of pin; pin
# mismatch still FAILs harness-pin-opencode; pin unset still WARNs.
# 46a. pin+version match but help lacks --standalone -> FAIL, exit 1
# (harness-pin-opencode itself still PASSes).
FIX="$TMP/fix-oc-nostandalone"; make_fixture "$FIX" match
export FAKE_OPENCODE_NO_STANDALONE=1
run_doctor "$BIN_OK" "$FIX"
unset FAKE_OPENCODE_NO_STANDALONE
eq "oc-nostandalone-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+harness-opencode-standalone' "$TMP/out" && grep -qE '^PASS[[:space:]]+harness-pin-opencode' "$TMP/out"; then ok "oc-nostandalone-fail-pin-pass"; else bad "oc-nostandalone-fail-pin-pass"; cat "$TMP/out"; fi
# 46b. pin+version match and help lists --standalone -> PASS, exit 0.
FIX="$TMP/fix-oc-standalone"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
eq "oc-standalone-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+harness-opencode-standalone' "$TMP/out"; then ok "oc-standalone-pass"; else bad "oc-standalone-pass"; cat "$TMP/out"; fi
# 46c. pin unset -> harness-pin-opencode WARN; standalone present PASSes.
FIX="$TMP/fix-oc-pinunset"; make_fixture "$FIX" unset
run_doctor "$BIN_OK" "$FIX"
eq "oc-pinunset-exit" "$rc" "0"
if grep -qE '^WARN[[:space:]]+harness-pin-opencode' "$TMP/out" && grep -qE '^PASS[[:space:]]+harness-opencode-standalone' "$TMP/out"; then ok "oc-pinunset-warn-standalone-pass"; else bad "oc-pinunset-warn-standalone-pass"; cat "$TMP/out"; fi
# 46d. pin unset AND help lacks --standalone -> FAIL regardless of pin.
FIX="$TMP/fix-oc-pinunset-nostandalone"; make_fixture "$FIX" unset
export FAKE_OPENCODE_NO_STANDALONE=1
run_doctor "$BIN_OK" "$FIX"
unset FAKE_OPENCODE_NO_STANDALONE
eq "oc-pinunset-nostandalone-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+harness-opencode-standalone' "$TMP/out"; then ok "oc-pinunset-nostandalone-fails-regardless-of-pin"; else bad "oc-pinunset-nostandalone-fails-regardless-of-pin"; cat "$TMP/out"; fi
# 46e. pin mismatch (help fine) -> FAIL harness-pin-opencode naming the pin.
FIX="$TMP/fix-oc-pinmismatch"; make_fixture "$FIX" match
sed -i 's/# HARNESS_OPENCODE_PIN=4.5.6/# HARNESS_OPENCODE_PIN=9.9.9/' "$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
eq "oc-pinmismatch-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+harness-pin-opencode' "$TMP/out" && grep -qF "HARNESS_OPENCODE_PIN" "$TMP/out" && grep -qE '^PASS[[:space:]]+harness-opencode-standalone' "$TMP/out"; then ok "oc-pinmismatch-fail-names-pin"; else bad "oc-pinmismatch-fail-names-pin"; cat "$TMP/out"; fi

# 47. Skill-index drift (PR-4): a generated local-skill fixture PASSes;
# corrupting the SKILL_DIRECTORY.md description FAILs skill-index naming
# the skill and exits 1; restoring the description PASSes again. The
# generator runs under the restricted shim PATH in this case.
FIX="$TMP/fix-skill-index"; make_fixture "$FIX" match
mkdir -p "$FIX/.agents/skills/demo-skill"
cp "$HERE/generate-skill-index.sh" "$FIX/scripts/generate-skill-index.sh"
chmod +x "$FIX/scripts/generate-skill-index.sh"
cat >"$FIX/.agents/skills/demo-skill/SKILL.md" <<'EOF'
---
name: demo-skill
description: >
  Demo skill for index tests. Use when a demo trigger arrives.
---

# Demo
EOF
cat >"$FIX/.agents/SKILL_DIRECTORY.md" <<'EOF'
# Directory

| Origin | Skill | Description | Locator |
| --- | --- | --- | --- |
| local | demo-skill | WRONG DESCRIPTION | .agents/skills/demo-skill |
| https://example.invalid/curated | curated-only | Curated description stays | https://example.invalid/curated-only |
EOF
cat >"$FIX/.agents/SKILL_SOURCES.md" <<'EOF'
# Sources

## Trigger registry

| Skill | Trigger | Signal |
|---|---|---|
| demo-skill | task | WRONG SIGNAL |
EOF
rc=0
PATH="$BIN_OK" "$REAL_BASH" "$FIX/scripts/generate-skill-index.sh" --root "$FIX" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "skill-gen-exit" "$rc" "0"
has "skill-gen-description" "$FIX/.agents/SKILL_DIRECTORY.md" "Demo skill for index tests"
has "skill-gen-signal" "$FIX/.agents/SKILL_SOURCES.md" "a demo trigger arrives"
has "skill-gen-curated-untouched" "$FIX/.agents/SKILL_DIRECTORY.md" "Curated description stays"
run_doctor "$BIN_OK" "$FIX"
eq "skill-index-clean-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+skill-index' "$TMP/out"; then ok "skill-index-clean-pass"; else bad "skill-index-clean-pass"; cat "$TMP/out"; fi
cp "$FIX/.agents/SKILL_DIRECTORY.md" "$TMP/skill-dir-backup"
sed -i 's/Demo skill for index tests/CORRUPTED DESCRIPTION/' "$FIX/.agents/SKILL_DIRECTORY.md"
run_doctor "$BIN_OK" "$FIX"
eq "skill-index-drift-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+skill-index' "$TMP/out"; then ok "skill-index-drift-fail"; else bad "skill-index-drift-fail"; cat "$TMP/out"; fi
has "skill-index-drift-names-skill" "$TMP/out" "demo-skill"
cp "$TMP/skill-dir-backup" "$FIX/.agents/SKILL_DIRECTORY.md"
run_doctor "$BIN_OK" "$FIX"
eq "skill-index-restored-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+skill-index' "$TMP/out"; then ok "skill-index-restored-pass"; else bad "skill-index-restored-pass"; cat "$TMP/out"; fi
# Missing trigger-registry row also counts as drift (ideas-intake-style):
# deleting the demo-skill registry row FAILs naming it; restoring PASSes.
cp "$FIX/.agents/SKILL_SOURCES.md" "$TMP/skill-src-backup"
sed -i '/demo-skill/d' "$FIX/.agents/SKILL_SOURCES.md"
run_doctor "$BIN_OK" "$FIX"
eq "skill-index-missing-row-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+skill-index' "$TMP/out"; then ok "skill-index-missing-row-fail"; else bad "skill-index-missing-row-fail"; cat "$TMP/out"; fi
has "skill-index-missing-row-names-skill" "$TMP/out" "demo-skill"
cp "$TMP/skill-src-backup" "$FIX/.agents/SKILL_SOURCES.md"
run_doctor "$BIN_OK" "$FIX"
eq "skill-index-row-restored-exit" "$rc" "0"
if grep -qE '^PASS[[:space:]]+skill-index' "$TMP/out"; then ok "skill-index-row-restored-pass"; else bad "skill-index-row-restored-pass"; cat "$TMP/out"; fi

# 48. Generator idempotence (PR-4): in the temp fixture copy above,
# running the generator twice more yields no diff to either index.
cp "$FIX/.agents/SKILL_DIRECTORY.md" "$TMP/skill-dir-snap"
cp "$FIX/.agents/SKILL_SOURCES.md" "$TMP/skill-src-snap"
rc=0
PATH="$BIN_OK" "$REAL_BASH" "$FIX/scripts/generate-skill-index.sh" --root "$FIX" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "skill-gen-rerun1-exit" "$rc" "0"
rc=0
PATH="$BIN_OK" "$REAL_BASH" "$FIX/scripts/generate-skill-index.sh" --root "$FIX" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "skill-gen-rerun2-exit" "$rc" "0"
if cmp -s "$TMP/skill-dir-snap" "$FIX/.agents/SKILL_DIRECTORY.md" \
   && cmp -s "$TMP/skill-src-snap" "$FIX/.agents/SKILL_SOURCES.md"; then
  ok "skill-gen-idempotent"
else
  bad "skill-gen-idempotent"
fi
has "skill-gen-idempotent-curated" "$FIX/.agents/SKILL_DIRECTORY.md" "Curated description stays"

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
