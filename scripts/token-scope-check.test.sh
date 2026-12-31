#!/usr/bin/env bash
# Offline tests for scripts/token-scope-check.sh: stub gh via
# TOKEN_SCOPE_GH_BIN only (no network, no real gh). Verifies the snapshot
# contract, scope verdicts, HTTP-failure verdicts, and that no-write
# errors (exit 4) preserve any prior snapshot byte-identical.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export ROLE_SCOPE_ALLOW_TESTS=1 # sonnet-audit-2 P2-1: env-hook seams (OWNER_CONFIRM_GH_BIN/GH_AGENT_BIN/GH_BIN/GH_AGENT) honored only under this flag
CHECK="$HERE/token-scope-check.sh"

TMP="$(mktemp -d /tmp/token-scope-check-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/bin" "$TMP/snap"
cat >"$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# Stub gh: prints canned -i headers/status from env, or fails transport.
printf '%s\n' "$@" >"${STUB_ARGV_LOG:?}"
if [ "${STUB_TRANSPORT:-0}" = "1" ]; then
  echo "dial tcp: network unreachable" >&2
  exit 1
fi
printf 'HTTP/2 %s\n' "${STUB_HTTP:-200}"
if [ "${STUB_NO_HEADER:-0}" != "1" ]; then
  printf 'X-OAuth-Scopes: %s\r\n' "${STUB_SCOPES:-repo}"
fi
printf 'x-github-request-id: stub\r\n\r\n{}\n'
exit "${STUB_EXIT:-0}"
EOF
chmod +x "$TMP/bin/gh"

printf 'GH_TOKEN=stub-agent-token\n' >"$TMP/gh-agent.env"
export STUB_ARGV_LOG="$TMP/argv.log"
export GH_AGENT_ENV="$TMP/gh-agent.env"
export TOKEN_SCOPE_GH_BIN="$TMP/bin/gh"
unset GH_TOKEN || true

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS + 1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }

run_check() { # <snap> [extra args...]; RC set, out/err in $TMP/{out,err}
  local snap="$1"; shift
  RC=0
  bash "$CHECK" --snapshot "$snap" --repo acme/app "$@" >"$TMP/out" 2>"$TMP/err" || RC=$?
}
row() { # <snap> -> "verdict<TAB>kind<TAB>bad"
  awk -F'\t' '/^#/ { next } $1 == "ts_epoch" { next } NF >= 4 { print $2 "\t" $3 "\t" $4; exit }' "$1"
}
reset_stub() {
  STUB_SCOPES="repo"; STUB_HTTP=200; STUB_EXIT=0; STUB_TRANSPORT=0; STUB_NO_HEADER=0
  export STUB_SCOPES STUB_HTTP STUB_EXIT STUB_TRANSPORT STUB_NO_HEADER
}

# 1. Classic token, minimum scope {repo}: PASS, exit 0, contract lines.
reset_stub
SNAP="$TMP/snap/pass.tsv"
run_check "$SNAP"
eq "classic-pass-exit" "$RC" "0"
eq "classic-pass-row" "$(row "$SNAP")" "$(printf 'PASS\tclassic\t-')"
eq "snapshot-line1" "$(sed -n '1p' "$SNAP")" "$(printf '# token-scope\t1')"
eq "snapshot-header" "$(sed -n '2p' "$SNAP")" "$(printf 'ts_epoch\tverdict\tkind\tbad_scopes')"
eq "snapshot-line-count" "$(wc -l <"$SNAP" | tr -d ' ')" "3"
eq "snapshot-no-tmp-leftovers" "$(ls -A "$TMP/snap")" "pass.tsv"
if grep -qxF -- "api" "$STUB_ARGV_LOG" && grep -qxF -- "-i" "$STUB_ARGV_LOG" \
  && grep -qxF -- "repos/acme/app" "$STUB_ARGV_LOG"; then
  ok "gh-call-shape"
else
  bad "gh-call-shape: $(cat "$STUB_ARGV_LOG"))"
fi

# 2. admin:org scope: FAIL written, exit 1, offending scope named.
reset_stub; STUB_SCOPES="repo, admin:org"
SNAP="$TMP/snap/admin.tsv"
run_check "$SNAP"
eq "admin-org-exit" "$RC" "1"
eq "admin-org-row" "$(row "$SNAP")" "$(printf 'FAIL\tclassic\tadmin:org')"

# 3. read:org scope: FAIL (contains org).
reset_stub; STUB_SCOPES="repo, read:org"
SNAP="$TMP/snap/read-org.tsv"
run_check "$SNAP"
eq "read-org-exit" "$RC" "1"
eq "read-org-row" "$(row "$SNAP")" "$(printf 'FAIL\tclassic\tread:org')"

# 4. delete_repo scope: FAIL.
reset_stub; STUB_SCOPES="repo, delete_repo"
SNAP="$TMP/snap/delete.tsv"
run_check "$SNAP"
eq "delete-repo-exit" "$RC" "1"
eq "delete-repo-row" "$(row "$SNAP")" "$(printf 'FAIL\tclassic\tdelete_repo')"

# 5. Extra workflow scope: WARN written, exit 0, extra listed.
reset_stub; STUB_SCOPES="repo, workflow"
SNAP="$TMP/snap/workflow.tsv"
run_check "$SNAP"
eq "workflow-warn-exit" "$RC" "0"
eq "workflow-warn-row" "$(row "$SNAP")" "$(printf 'WARN\tclassic\tworkflow')"

# 6. No X-OAuth-Scopes header (fine-grained/App): WARN, unverifiable.
reset_stub; STUB_NO_HEADER=1
SNAP="$TMP/snap/fine.tsv"
run_check "$SNAP"
eq "fine-grained-exit" "$RC" "0"
eq "fine-grained-row" "$(row "$SNAP")" "$(printf 'WARN\tfine-grained\t-')"

# 7. HTTP 401: FAIL token-invalid WRITTEN, exit 1.
reset_stub; STUB_HTTP=401; STUB_EXIT=1; STUB_NO_HEADER=1
SNAP="$TMP/snap/bad401.tsv"
run_check "$SNAP"
eq "http401-exit" "$RC" "1"
eq "http401-row" "$(row "$SNAP")" "$(printf 'FAIL\tclassic-or-unknown\ttoken-invalid')"

# 7b. HTTP 403/404: FAIL no-repo-access written.
reset_stub; STUB_HTTP=404; STUB_EXIT=1; STUB_NO_HEADER=1
SNAP="$TMP/snap/noaccess.tsv"
run_check "$SNAP"
eq "http404-exit" "$RC" "1"
eq "http404-row" "$(row "$SNAP")" "$(printf 'FAIL\tclassic-or-unknown\tno-repo-access')"

# 8. Transport failure: exit 4, prior snapshot preserved byte-identical.
reset_stub; STUB_TRANSPORT=1
SNAP="$TMP/snap/preserve.tsv"
printf 'PRIOR-SNAPSHOT\n' >"$SNAP"
cp "$SNAP" "$TMP/snap/preserve.before"
run_check "$SNAP"
eq "transport-exit" "$RC" "4"
if cmp -s "$SNAP" "$TMP/snap/preserve.before"; then ok "transport-preserves-prior"; else bad "transport-preserves-prior"; fi

# 9. Missing env file + no GH_TOKEN in env: exit 4, nothing written.
reset_stub
mkdir -p "$TMP/snap2"
SNAP="$TMP/snap2/none.tsv"
RC=0
env -u GH_TOKEN GH_AGENT_ENV="$TMP/no-such.env" TOKEN_SCOPE_GH_BIN="$TMP/bin/gh" \
  bash "$CHECK" --snapshot "$SNAP" --repo acme/app >"$TMP/out" 2>"$TMP/err" || RC=$?
eq "missing-env-exit" "$RC" "4"
if [ ! -e "$SNAP" ]; then ok "missing-env-no-write"; else bad "missing-env-no-write"; fi
if grep -qF -- "no agent token configured" "$TMP/err"; then ok "missing-env-msg"; else bad "missing-env-msg: $(cat "$TMP/err")"; fi

# 10. --snapshot with no argument: usage, exit 64.
RC=0
bash "$CHECK" --snapshot >"$TMP/out" 2>"$TMP/err" || RC=$?
eq "snapshot-noarg-exit" "$RC" "64"
if grep -qF -- "--snapshot needs a path" "$TMP/err"; then ok "snapshot-noarg-msg"; else bad "snapshot-noarg-msg: $(cat "$TMP/err")"; fi

# 11. Repo derived from git remote origin of TOKEN_SCOPE_ROOT (ssh form).
reset_stub
mkdir -p "$TMP/fakeroot/scripts"
printf '# WORKSPACE_SLUG=fakews\n' >"$TMP/fakeroot/scripts/workspace.conf"
git init -q "$TMP/fakeroot" 2>/dev/null || true
git -C "$TMP/fakeroot" remote add origin "git@github.com:acme/derived.git" 2>/dev/null || true
SNAP="$TMP/snap/derived.tsv"
RC=0
TOKEN_SCOPE_ROOT="$TMP/fakeroot" bash "$CHECK" --snapshot "$SNAP" >"$TMP/out" 2>"$TMP/err" || RC=$?
eq "derived-repo-exit" "$RC" "0"
if grep -qxF -- "repos/acme/derived" "$STUB_ARGV_LOG"; then ok "derived-repo-used"; else bad "derived-repo-used: $(cat "$STUB_ARGV_LOG" 2>/dev/null)"; fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
