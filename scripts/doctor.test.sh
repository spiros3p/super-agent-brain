#!/usr/bin/env bash
# Offline tests for scripts/doctor.sh: PATH-shim fake binaries only
# (no real dsh/opencode, no network). Fixture roots + workspace.conf variants.
# Run: bash scripts/doctor.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export ROLE_SCOPE_ALLOW_TESTS=1 # sonnet-audit-2 P2-1: env-hook seams (OWNER_CONFIRM_GH_BIN/GH_AGENT_BIN/GH_BIN/GH_AGENT) honored only under this flag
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
  for b in dsh opencode git jq rg shellcheck python3 gh supervisorctl setsid gitleaks curl timeout id sudo setpriv iptables nft; do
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
      id)
        cat >"$dir/id" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -u) [ "${2:-}" = "${FAKE_SANDBOX_USER:-sabo-exec}" ] && { printf '%s\n' "${FAKE_ID_UID:-99001}"; exit 0; }; exit 1 ;;
  -g) [ "${2:-}" = "${FAKE_SANDBOX_USER:-sabo-exec}" ] && { printf '%s\n' "${FAKE_ID_GID:-99001}"; exit 0; }; exit 1 ;;
  *) exit 1 ;;
esac
EOF
        ;;
      sudo)
        cat >"$dir/sudo" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-n" ] && shift
while case "${1:-}" in *=*) true ;; *) false ;; esac; do shift; done
[ "${FAKE_SUDO_FAIL:-0}" = "1" ] && exit 1
exec "$@"
EOF
        ;;
      iptables)
        cat >"$dir/iptables" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -C) [ "${FAKE_EGRESS_RULE:-0}" = "1" ] ;;
  -S)
    if [ "${FAKE_EGRESS_SPLIT:-0}" = "1" ]; then
      echo "-N SABO-EGRESS"
      echo "-A SABO-EGRESS -m owner --uid-owner ${FAKE_ID_UID:-99001} -j RETURN"
      echo "-A SABO-EGRESS -m owner --uid-owner 999 -j DROP"
    elif [ "${FAKE_EGRESS_RULE:-0}" = "1" ]; then
      echo "-N SABO-EGRESS"
      echo "-A SABO-EGRESS -m owner --uid-owner ${FAKE_ID_UID:-99001} -j DROP"
    fi ;;
  *) exit 1 ;;
esac
EOF
        ;;
      nft)
        cat >"$dir/nft" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "list table inet sabo_egress")
    if [ "${FAKE_EGRESS_SPLIT:-0}" = "1" ]; then
      printf 'table inet sabo_egress {\n chain output {\n  meta skuid %s accept\n  meta skuid 999 drop\n }\n}\n' "${FAKE_ID_UID:-99001}"
    elif [ "${FAKE_EGRESS_RULE:-0}" = "1" ]; then
      printf 'table inet sabo_egress { chain output { meta skuid %s drop } }\n' "${FAKE_ID_UID:-99001}"
    fi ;;
  *) exit 1 ;;
esac
EOF
        ;;
      setpriv)
        cat >"$dir/setpriv" <<'EOF'
#!/usr/bin/env bash
[ "${FAKE_SETPRIV_FAIL:-0}" = "1" ] && exit 1
for a in "$@"; do case "$a" in --reuid=*) printf '%s\n' "${a#--reuid=}" ;; esac; done
exit 0
EOF
        ;;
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
  cp "$HERE/pr-gate.sh" "$dir/scripts/pr-gate.sh"
  for s in run-tests dispatch-guard opencode-exec doctor; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/scripts/$s.sh"
    chmod +x "$dir/scripts/$s.sh"
  done
  printf '#!/usr/bin/env bash\necho "executor-preflight: PASS: gh auth stub"\nexit 0\n' \
    >"$dir/scripts/executor-preflight.sh"
  chmod +x "$dir/scripts/executor-preflight.sh"
  printf '{}\n' >"$dir/opencode/models/build.json"
  case "$mode" in
    match)
      printf '%s\n' '# WORKSPACE_SLUG=testslug' '# HARNESS_DSH_PIN=1.2.3' \
        '# HARNESS_OPENCODE_PIN=4.5.6' '# OWNER_CONFIRM_USER=test-owner' >"$dir/scripts/workspace.conf" ;;
    mismatch)
      printf '%s\n' '# WORKSPACE_SLUG=testslug' '# HARNESS_DSH_PIN=9.9.9' \
        '# HARNESS_OPENCODE_PIN=4.5.6' '# OWNER_CONFIRM_USER=test-owner' >"$dir/scripts/workspace.conf" ;;
    unset)
      printf '%s\n' '# WORKSPACE_SLUG=testslug' '# HARNESS_DSH_PIN=' \
        '# HARNESS_OPENCODE_PIN=' '# OWNER_CONFIRM_USER=test-owner' >"$dir/scripts/workspace.conf" ;;
    noslug)
      printf '%s\n' '# HARNESS_DSH_PIN=1.2.3' '# OWNER_CONFIRM_USER=test-owner' >"$dir/scripts/workspace.conf" ;;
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

# 17. Token-scope (G4): offline default adds WARN skipped line, exit 0.
FIX="$TMP/fix-token-offline"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
eq "token-offline-exit" "$rc" "0"
has "token-offline-warn" "$TMP/out" "token-scope"
has "token-offline-skipped" "$TMP/out" "skipped (offline); run doctor.sh --network"

# 18. Token-scope (G4): --network with stubbed writer FAIL -> doctor FAIL exit 1.
FIX="$TMP/fix-token-fail"; make_fixture "$FIX" match
cat >"$TMP/writer-fail.sh" <<'EOF'
#!/usr/bin/env bash
snap=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --snapshot) snap="$2"; shift 2 ;;
    *) shift ;;
  esac
done
{
  printf '# token-scope\t1\n'
  printf 'ts_epoch\tverdict\tkind\tbad_scopes\n'
  printf '1234567890\tFAIL\tclassic\tadmin:org\n'
} >"$snap"
echo "token-scope: FAIL kind=classic bad_scopes=admin:org"
exit 1
EOF
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" TOKEN_SCOPE_CHECK_BIN="$TMP/writer-fail.sh" \
  OPENCODE_EXEC_STATE="$FIX/state" "$REAL_BASH" "$DOCTOR" --network \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "token-network-fail-exit" "$rc" "1"
has "token-network-fail-check" "$TMP/out" "token-scope"
has "token-network-fail-detail" "$TMP/out" "admin:org"

# 19. Token-scope (G4): writer transport exit 4 -> doctor WARN, exit 0.
FIX="$TMP/fix-token-transport"; make_fixture "$FIX" match
printf '#!/usr/bin/env bash\necho "token-scope-check: no agent token configured" >&2\nexit 4\n' \
  >"$TMP/writer-none.sh"
chmod +x "$TMP/writer-none.sh"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" TOKEN_SCOPE_CHECK_BIN="$TMP/writer-none.sh" \
  OPENCODE_EXEC_STATE="$FIX/state" "$REAL_BASH" "$DOCTOR" --network \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "token-network-transport-exit" "$rc" "0"
has "token-network-transport-warn" "$TMP/out" "token-scope check unavailable"
if grep -qE '^FAIL[[:space:]]+token-scope' "$TMP/out"; then
  bad "token-network-transport-not-fail"
else
  ok "token-network-transport-not-fail"
fi

# 19b. Token-scope (G4 residual): TOKEN_SCOPE_SNAPSHOT_FILE override is
# honoured by doctor identically to dispatch-guard (custom path written +
# read back; default state path untouched).
FIX="$TMP/fix-token-override"; make_fixture "$FIX" match
CUSTOM_SNAP="$TMP/custom-scope.tsv"
rc=0
PATH="$BIN_OK" DOCTOR_ROOT="$FIX" TOKEN_SCOPE_CHECK_BIN="$TMP/writer-fail.sh" \
  TOKEN_SCOPE_SNAPSHOT_FILE="$CUSTOM_SNAP" OPENCODE_EXEC_STATE="$FIX/state" \
  "$REAL_BASH" "$DOCTOR" --network >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "token-override-exit" "$rc" "1"
if [ -f "$CUSTOM_SNAP" ]; then ok "token-override-written"; else bad "token-override-written (missing $CUSTOM_SNAP)"; fi
if [ ! -e "$FIX/state/token-scope.tsv" ]; then ok "token-override-default-untouched"; else bad "token-override-default-untouched ($FIX/state/token-scope.tsv exists)"; fi
has "token-override-detail" "$TMP/out" "admin:org"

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
printf '# OWNER_CONFIRM_USER=test-owner\n' >"$FIX/scripts/workspace.local.conf"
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
printf '# OWNER_CONFIRM_USER=test-owner\n' >"$FIX/scripts/workspace.local.conf"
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

# 40. Tiered deps (S3; R2): flock/pgrep absent -> FAIL + exit 1 each
#     (free removed entirely); present in clean shim -> PASS lines.
FIX="$TMP/fix-deps-present"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
eq "deps-present-exit" "$rc" "0"
for _db in flock pgrep supervisorctl setsid gitleaks curl; do
  if grep -qE "^PASS[[:space:]]+binary-${_db}([[:space:]]|$)" "$TMP/out"; then ok "deps-present-pass-$_db"; else bad "deps-present-pass-$_db"; fi
done
for _db in flock pgrep gitleaks; do
  BIN_NODEP="$TMP/bin-no${_db}"; make_bin "$BIN_NODEP" "$_db"
  FIX="$TMP/fix-dep-no${_db}"; make_fixture "$FIX" match
  run_doctor "$BIN_NODEP" "$FIX"
  eq "dep-${_db}-absent-exit" "$rc" "1"
  if grep -qE "^FAIL[[:space:]]+binary-${_db}([[:space:]]|$)" "$TMP/out"; then ok "dep-${_db}-absent-fail"; else bad "dep-${_db}-absent-fail"; fi
done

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

# 43. Timeout tier (sonnet-audit S5 fix): absent timeout FAILs while
#     EXEC_TIMEOUT_SEC is enabled (default), WARNs when explicitly 0.
BIN_TOUT="$TMP/bin-notimeout"; make_bin "$BIN_TOUT" timeout
FIX="$TMP/fix-timeout-enabled"; make_fixture "$FIX" match
run_doctor "$BIN_TOUT" "$FIX"
eq "timeout-absent-enabled-exit" "$rc" "1"
if grep -qE "^FAIL[[:space:]]+binary-timeout" "$TMP/out" && grep -qF "EXEC_TIMEOUT_SEC" "$TMP/out"; then ok "timeout-absent-enabled-fail"; else bad "timeout-absent-enabled-fail"; cat "$TMP/out"; fi
printf '# EXEC_TIMEOUT_SEC=0\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_TOUT" "$FIX"
eq "timeout-absent-disabled-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+binary-timeout" "$TMP/out"; then ok "timeout-absent-disabled-warn"; else bad "timeout-absent-disabled-warn"; cat "$TMP/out"; fi

# 42. Approver resolution (audit-fixes S2/U1): conf_value_local unit
#     cases (sourced conf-lib) + doctor PASS naming the source file,
#     FAIL when unresolved anywhere, local-overrides-tracked naming.
. "$HERE/conf-lib.sh"
mkdir -p "$TMP/cvl"
printf '# OWNER_CONFIRM_USER=tracked-user\n' >"$TMP/cvl/workspace.conf"
printf '# OWNER_CONFIRM_USER=local-user\n' >"$TMP/cvl/workspace.local.conf"
eq "cvl-local-wins" "$(conf_value_local "$TMP/cvl/workspace.conf" OWNER_CONFIRM_USER)" "local-user"
printf '# OWNER_CONFIRM_USER=\n' >"$TMP/cvl/workspace.local.conf"
eq "cvl-empty-local-falls-through" "$(conf_value_local "$TMP/cvl/workspace.conf" OWNER_CONFIRM_USER)" "tracked-user"
rm -f "$TMP/cvl/workspace.local.conf"
eq "cvl-absent-local-falls-through" "$(conf_value_local "$TMP/cvl/workspace.conf" OWNER_CONFIRM_USER)" "tracked-user"
printf '# OWNER_CONFIRM_USER=first-local\n# OWNER_CONFIRM_USER=\n# OWNER_CONFIRM_USER=last-local\n' >"$TMP/cvl/workspace.local.conf"
eq "cvl-last-nonempty-in-local" "$(conf_value_local "$TMP/cvl/workspace.conf" OWNER_CONFIRM_USER)" "last-local"
# Release-scan guard (S2 fix, raw scan): tracked repo conf carries NO
# commented-or-bare non-empty OWNER_CONFIRM_USER line anywhere, and the
# exact empty template line is present.
if grep -Eq '^[[:space:]]*#[[:space:]]*OWNER_CONFIRM_USER=[[:space:]]*[^[:space:]]|^OWNER_CONFIRM_USER=[^[:space:]]' "$HERE/workspace.conf"; then
  bad "tracked-conf-raw-scan-empty-approver"
else
  ok "tracked-conf-raw-scan-empty-approver"
fi
if grep -qxF -- "# OWNER_CONFIRM_USER=" "$HERE/workspace.conf"; then ok "tracked-conf-empty-template-line"; else bad "tracked-conf-empty-template-line"; fi
# Doctor: local-only PASS names the local file.
FIX="$TMP/fix-approver-local"; make_fixture "$FIX" match
sed -i '/OWNER_CONFIRM_USER/d' "$FIX/scripts/workspace.conf"
printf '# OWNER_CONFIRM_USER=local-only-user\n' >"$FIX/scripts/workspace.local.conf"
run_doctor "$BIN_OK" "$FIX"
if grep -qE "^PASS[[:space:]]+approver-owner[[:space:]]+resolved from scripts/workspace\.local\.conf" "$TMP/out"; then ok "approver-local-only-pass-names-local"; else bad "approver-local-only-pass-names-local"; cat "$TMP/out"; fi
# Doctor: both set -> PASS names local (precedence).
printf '# OWNER_CONFIRM_USER=test-owner\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
if grep -qE "^PASS[[:space:]]+approver-owner[[:space:]]+resolved from scripts/workspace\.local\.conf" "$TMP/out"; then ok "approver-local-overrides-tracked"; else bad "approver-local-overrides-tracked"; cat "$TMP/out"; fi
# Doctor: unresolved anywhere -> FAIL naming the init fix.
rm -f "$FIX/scripts/workspace.local.conf"
sed -i '/OWNER_CONFIRM_USER/d' "$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
eq "approver-unresolved-exit" "$rc" "1"
if grep -qE "^FAIL[[:space:]]+approver-owner" "$TMP/out" && grep -qF -- "--owner-confirm-user" "$TMP/out"; then ok "approver-unresolved-fail-names-fix"; else bad "approver-unresolved-fail-names-fix"; cat "$TMP/out"; fi

# 44. Default-branch ruleset (sonnet-audit S6): --network PASSes with a
#     covering active ruleset (gh stub via FAKE_* envs), WARNs when
#     none/unparseable; offline always WARN-skips (checked in §41 area
#     output via the network case below re-run offline).
FIX="$TMP/fix-ruleset"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
if grep -qE "^WARN[[:space:]]+ruleset-default-branch[[:space:]]+skipped offline" "$TMP/out"; then ok "ruleset-offline-warn-skip"; else bad "ruleset-offline-warn-skip"; cat "$TMP/out"; fi
export GH_AGENT_BIN="$BIN_OK/gh" FAKE_GIT_REMOTE="https://github.com/owner/repo.git" FAKE_RULESETS_JSON='[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":[]}}}]'
run_doctor "$BIN_OK" "$FIX" --network
if grep -qE "^PASS[[:space:]]+ruleset-default-branch" "$TMP/out"; then ok "ruleset-network-covering-pass"; else bad "ruleset-network-covering-pass"; cat "$TMP/out"; fi
export FAKE_RULESETS_JSON='[]'
run_doctor "$BIN_OK" "$FIX" --network
eq "ruleset-none-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+ruleset-default-branch" "$TMP/out"; then ok "ruleset-none-warn"; else bad "ruleset-none-warn"; cat "$TMP/out"; fi
export FAKE_RULESETS_JSON='not-json{{'
run_doctor "$BIN_OK" "$FIX" --network
eq "ruleset-unparseable-exit" "$rc" "0"
if grep -qE "^WARN[[:space:]]+ruleset-default-branch" "$TMP/out"; then ok "ruleset-unparseable-warn"; else bad "ruleset-unparseable-warn"; cat "$TMP/out"; fi

# 45. Sandbox user (P2-6a): unset -> single WARN; set+resolvable+probe ok ->
# PASS lines; set+missing -> FAIL; set+probe fail -> FAIL probe.
FIX="$TMP/fix-sandbox"; make_fixture "$FIX" match
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^WARN[[:space:]]+sandbox-user[[:space:]]+unset' "$TMP/out"; then ok "sandbox-unset-warn"; else bad "sandbox-unset-warn"; cat "$TMP/out"; fi
printf '# EXEC_SANDBOX_USER=sabo-exec\n# EXEC_MODEL_PROXY=1\n' >>"$FIX/scripts/workspace.conf"
mkdir -p "$FIX/.opencode-exec-sessions"; chmod 2770 "$FIX/.opencode-exec-sessions"
export FAKE_SANDBOX_USER="sabo-exec"
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^PASS[[:space:]]+sandbox-user' "$TMP/out" && grep -qE '^PASS[[:space:]]+sandbox-drop-probe' "$TMP/out" && grep -qE '^PASS[[:space:]]+sandbox-runtime-root' "$TMP/out" && grep -qE '^PASS[[:space:]]+sandbox-proxy-required' "$TMP/out"; then ok "sandbox-user-probe-runtime-pass"; else bad "sandbox-user-probe-runtime-pass"; cat "$TMP/out"; fi
FIX="$TMP/fix-sandbox-noproxy"; make_fixture "$FIX" match
printf '# EXEC_SANDBOX_USER=sabo-exec\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
eq "sandbox-proxy-required-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+sandbox-proxy-required' "$TMP/out"; then ok "sandbox-proxy-required-fail"; else bad "sandbox-proxy-required-fail"; cat "$TMP/out"; fi
printf '# EXEC_SANDBOX_USER=nosuchuser999\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
eq "sandbox-missing-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+sandbox-user' "$TMP/out"; then ok "sandbox-missing-fail"; else bad "sandbox-missing-fail"; cat "$TMP/out"; fi
printf '# EXEC_SANDBOX_USER=sabo-exec\n' >>"$FIX/scripts/workspace.conf"
mkdir -p "$FIX/.opencode-exec-sessions"; chmod 750 "$FIX/.opencode-exec-sessions"
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^FAIL[[:space:]]+sandbox-runtime-root' "$TMP/out"; then ok "sandbox-runtime-root-mode-fail"; else bad "sandbox-runtime-root-mode-fail"; cat "$TMP/out"; fi
chmod 2770 "$FIX/.opencode-exec-sessions"
# Egress-firewall checks (P2-7): on+rule present PASS; on+absent FAIL naming
# provisioning; on without sandbox user FAIL naming both keys; sandbox
# set + egress unset -> WARN.
printf '# EXEC_EGRESS_FIREWALL=1\n' >>"$FIX/scripts/workspace.conf"
export FAKE_EGRESS_RULE=1
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^PASS[[:space:]]+egress-firewall' "$TMP/out"; then ok "egress-rule-present-pass"; else bad "egress-rule-present-pass"; cat "$TMP/out"; fi
export FAKE_EGRESS_RULE=0
run_doctor "$BIN_OK" "$FIX"
eq "egress-rule-absent-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+egress-firewall.*exec-user-setup\.sh --egress' "$TMP/out"; then ok "egress-rule-absent-fail-names-provisioning"; else bad "egress-rule-absent-fail-names-provisioning"; cat "$TMP/out"; fi
FIX="$TMP/fix-egress-nosandbox"; make_fixture "$FIX" match
printf '# EXEC_EGRESS_FIREWALL=1\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
eq "egress-nosandbox-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+egress-firewall.*EXEC_SANDBOX_USER' "$TMP/out"; then ok "egress-nosandbox-fail-names-both-keys"; else bad "egress-nosandbox-fail-names-both-keys"; cat "$TMP/out"; fi
FIX="$TMP/fix-egress-warn"; make_fixture "$FIX" match
printf '# EXEC_SANDBOX_USER=sabo-exec\n' >>"$FIX/scripts/workspace.conf"
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^WARN[[:space:]]+egress-firewall' "$TMP/out"; then ok "egress-off-sandbox-warn"; else bad "egress-off-sandbox-warn"; cat "$TMP/out"; fi
# Split-rule fixtures (P2-7 fix): uid RETURN/accept on one line + other-uid
# DROP/drop on another must NOT satisfy presence (same-line rule required).
FIX="$TMP/fix-egress-split-ipt"; make_fixture "$FIX" match
printf '# EXEC_SANDBOX_USER=sabo-exec\n# EXEC_MODEL_PROXY=1\n# EXEC_EGRESS_FIREWALL=1\n' >>"$FIX/scripts/workspace.conf"
export FAKE_EGRESS_RULE=1 FAKE_EGRESS_SPLIT=1
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^FAIL[[:space:]]+egress-firewall' "$TMP/out"; then ok "egress-split-iptables-fail"; else bad "egress-split-iptables-fail"; cat "$TMP/out"; fi
BIN_NOIPT="$TMP/bin-noipt"; make_bin "$BIN_NOIPT" iptables
run_doctor "$BIN_NOIPT" "$FIX"
eq "egress-split-nft-exit" "$rc" "1"
if grep -qE '^FAIL[[:space:]]+egress-firewall' "$TMP/out"; then ok "egress-split-nft-fail"; else bad "egress-split-nft-fail"; cat "$TMP/out"; fi
export FAKE_EGRESS_SPLIT=0
export FAKE_SETPRIV_FAIL=1
run_doctor "$BIN_OK" "$FIX"
if grep -qE '^FAIL[[:space:]]+sandbox-drop-probe' "$TMP/out"; then ok "sandbox-probe-fail"; else bad "sandbox-probe-fail"; cat "$TMP/out"; fi
export FAKE_SETPRIV_FAIL=0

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

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
