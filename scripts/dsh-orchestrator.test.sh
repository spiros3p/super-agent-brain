#!/usr/bin/env bash
# Offline tests for scripts/dsh-orchestrator.sh: stub `dsh` binary only
# (PATH stub + DSH_BIN override, no real dsh), fixture auth.json via
# OPENCODE_AUTH_FILE / XDG_DATA_HOME. Asserts launch args, cwd, and
# which provider key is selected for primary vs --fallback.
# Run: bash scripts/dsh-orchestrator.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ORCH="$HERE/dsh-orchestrator.sh"
ROOT="$(dirname "$HERE")"
REAL_BASH="$(command -v bash)"
REAL_RM="$(command -v rm)"
ORIG_PATH="$PATH"

TMP="$(mktemp -d /tmp/dsh-orchestrator-test.XXXXXX)"
cleanup() { "$REAL_RM" -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS + 1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }

# Stub dsh: logs marker/cwd/argv/env keys to $DSH_STUB_LOG, exits 0.
make_dsh_stub() { # <path>
  mkdir -p "$(dirname "$1")"
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
{
  printf 'marker=%s\n' "${DSH_STUB_MARKER-<unset>}"
  printf 'pwd=%s\n' "$PWD"
  for a in "$@"; do printf 'argv=%s\n' "$a"; done
  printf 'OPENCODE_GO_API_KEY=%s\n' "${OPENCODE_GO_API_KEY-<unset>}"
  printf 'NVIDIA_API_KEY=%s\n' "${NVIDIA_API_KEY-<unset>}"
  printf 'SEARXNG_URL=%s\n' "${SEARXNG_URL-<unset>}"
} >"${DSH_STUB_LOG:?}"
EOF
  chmod +x "$1"
}
mkdir -p "$TMP/emptybin"
STUB_PATH_BIN="$TMP/pathbin"; STUB_BIN_BIN="$TMP/binbin"
make_dsh_stub "$STUB_PATH_BIN/dsh"
make_dsh_stub "$STUB_BIN_BIN/dsh"

# Fixture auth files.
AUTH_BOTH="$TMP/auth-both.json"
AUTH_GO_ONLY="$TMP/auth-go.json"
AUTH_NV_ONLY="$TMP/auth-nv.json"
printf '%s\n' '{"opencode-go":{"key":"go-auth-key"},"nvidia":{"key":"nv-auth-key"}}' >"$AUTH_BOTH"
printf '%s\n' '{"opencode-go":{"key":"go-auth-key"}}' >"$AUTH_GO_ONLY"
printf '%s\n' '{"nvidia":{"key":"nv-auth-key"}}' >"$AUTH_NV_ONLY"

stub_field() { # <log> <key>
  if [ -f "$1" ]; then sed -n "s/^$2=//p" "$1" | head -n 1; else printf '<no-log>'; fi
}
argv_args() { # <log> — argv lines joined with single spaces
  if [ -f "$1" ]; then sed -n 's/^argv=//p' "$1" | paste -sd' ' -; else printf '<no-log>'; fi
}
no_launch() { # <name> <log> — stub must not have run
  if [ -e "$2" ]; then bad "$1 (stub launched unexpectedly)"; else ok "$1"; fi
}

# Clean env per case: unset every var the script reads, PATH stub first.
reset_env() {
  unset OPENCODE_GO_API_KEY NVIDIA_API_KEY DSH_BIN DSH_PROFILE OPENCODE_AUTH_FILE SEARXNG_URL XDG_DATA_HOME
  export PATH="$STUB_PATH_BIN:$ORIG_PATH"
  export DSH_STUB_MARKER=path
}
run_orch() { # <case-name> [orch args...]
  local name="$1"; shift
  LOG="$TMP/$name.log"
  "$REAL_RM" -f "$LOG"
  rc=0
  DSH_STUB_LOG="$LOG" "$REAL_BASH" "$ORCH" "$@" >"$TMP/$name.out" 2>"$TMP/$name.err" || rc=$?
}

# 1. Primary: PATH stub dsh, default profile web, orchestrator.yml patch,
#    opencode-go key loaded from auth file, cwd = repo root, extra args
#    passthrough (argv count proves "two words" stayed one arg).
reset_env; export OPENCODE_AUTH_FILE="$AUTH_BOTH"
run_orch primary hello "two words"
eq "primary-exit" "$rc" "0"
eq "primary-marker" "$(stub_field "$LOG" marker)" "path"
eq "primary-pwd" "$(stub_field "$LOG" pwd)" "$ROOT"
eq "primary-argv" "$(argv_args "$LOG")" "--profile web --patch $ROOT/dsh/models/orchestrator.yml hello two words"
eq "primary-argv-count" "$(grep -c '^argv=' "$LOG")" "6"
eq "primary-go-key" "$(stub_field "$LOG" OPENCODE_GO_API_KEY)" "go-auth-key"
eq "primary-searxng-unset" "$(stub_field "$LOG" SEARXNG_URL)" "<unset>"

# 2. Fallback: --fallback selects orchestrator-fallback.yml (and is NOT
#    passed through), DSH_PROFILE overrides web, nvidia key required
#    from auth, inherited SEARXNG_URL passes untouched.
reset_env; export OPENCODE_AUTH_FILE="$AUTH_BOTH" DSH_PROFILE=customprof SEARXNG_URL="http://search.invalid"
run_orch fallback --fallback extra1
eq "fallback-exit" "$rc" "0"
eq "fallback-argv" "$(argv_args "$LOG")" "--profile customprof --patch $ROOT/dsh/models/orchestrator-fallback.yml extra1"
eq "fallback-pwd" "$(stub_field "$LOG" pwd)" "$ROOT"
eq "fallback-nv-key" "$(stub_field "$LOG" NVIDIA_API_KEY)" "nv-auth-key"
eq "fallback-searxng" "$(stub_field "$LOG" SEARXNG_URL)" "http://search.invalid"

# 3. Env preset wins over auth file; with the required key preset, a
#    missing auth file is tolerated for the non-required nvidia key.
reset_env; _k="go-env-key"; export OPENCODE_GO_API_KEY="$_k" OPENCODE_AUTH_FILE="$TMP/no-such-auth.json"
run_orch envwins
eq "envwins-exit" "$rc" "0"
eq "envwins-go-key" "$(stub_field "$LOG" OPENCODE_GO_API_KEY)" "go-env-key"
eq "envwins-nv-unset" "$(stub_field "$LOG" NVIDIA_API_KEY)" "<unset>"

# 4. Primary with no opencode-go key in auth: exit 4 naming the key,
#    stub never launched.
reset_env; export OPENCODE_AUTH_FILE="$AUTH_NV_ONLY"
run_orch missing-go
eq "missing-go-exit" "$rc" "4"
has "missing-go-err" "$TMP/missing-go.err" "dsh-orchestrator: no OPENCODE_GO_API_KEY in $AUTH_NV_ONLY"
no_launch "missing-go-no-launch" "$LOG"

# 5. Fallback with no nvidia key in auth: exit 4 naming the key.
reset_env; export OPENCODE_AUTH_FILE="$AUTH_GO_ONLY"
run_orch missing-nv --fallback
eq "missing-nv-exit" "$rc" "4"
has "missing-nv-err" "$TMP/missing-nv.err" "dsh-orchestrator: no NVIDIA_API_KEY in $AUTH_GO_ONLY"
no_launch "missing-nv-no-launch" "$LOG"

# 6. Required key but auth file unreadable: exit 4 naming the file.
reset_env; export OPENCODE_AUTH_FILE="$TMP/no-such-auth.json"
run_orch missing-auth
eq "missing-auth-exit" "$rc" "4"
has "missing-auth-err" "$TMP/missing-auth.err" "dsh-orchestrator: cannot read $TMP/no-such-auth.json"
no_launch "missing-auth-no-launch" "$LOG"

# 7. DSH_BIN beats the PATH stub.
reset_env; export OPENCODE_AUTH_FILE="$AUTH_BOTH" DSH_BIN="$STUB_BIN_BIN/dsh" DSH_STUB_MARKER=bin
run_orch bin-override
eq "bin-override-exit" "$rc" "0"
eq "bin-override-marker" "$(stub_field "$LOG" marker)" "bin"
eq "bin-override-argv" "$(argv_args "$LOG")" "--profile web --patch $ROOT/dsh/models/orchestrator.yml"

# 8. No dsh on PATH and no DSH_BIN: exit 4 before any launch concern.
reset_env; export PATH="$TMP/emptybin" OPENCODE_AUTH_FILE="$AUTH_BOTH"
run_orch nodsh
export PATH="$STUB_PATH_BIN:$ORIG_PATH" # restricted PATH was for the script only
eq "nodsh-exit" "$rc" "4"
has "nodsh-err" "$TMP/nodsh.err" "dsh-orchestrator: dsh not found in PATH"
no_launch "nodsh-no-launch" "$LOG"

# 9. Auth default via XDG_DATA_HOME when OPENCODE_AUTH_FILE is unset:
#    $XDG_DATA_HOME/opencode/auth.json supplies the primary key.
reset_env; export XDG_DATA_HOME="$TMP/xdg"
mkdir -p "$TMP/xdg/opencode"
printf '%s\n' '{"opencode-go":{"key":"go-auth-key"}}' >"$TMP/xdg/opencode/auth.json"
run_orch xdg-default
eq "xdg-default-exit" "$rc" "0"
eq "xdg-default-go-key" "$(stub_field "$LOG" OPENCODE_GO_API_KEY)" "go-auth-key"

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
