#!/usr/bin/env bash
# Offline tests for scripts/bootstrap.sh: temp workspace.conf with local
# bare remotes only (no network). Verifies the clone/fetch loop lands
# child dirs at the right paths, FILL/blank remotes skip, and the
# warn-only doctor / sabo dry-run hooks never fail bootstrap.
# Run: bash scripts/bootstrap.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOOTSTRAP_SRC="$HERE/bootstrap.sh"

TMP="$(mktemp -d /tmp/bootstrap-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS + 1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }

# --- Local bare remotes: src repo with one commit -> bare clone. ---
make_bare() { # <name>
  local src="$TMP/src-$1"
  mkdir -p "$src" "$TMP/remotes"
  git init -q "$src"
  git -C "$src" config user.email "test@example.invalid"
  git -C "$src" config user.name "Test User"
  printf '%s content\n' "$1" >"$src/$1.txt"
  git -C "$src" add -A
  git -C "$src" commit -qm "base $1"
  git clone -q --bare "$src" "$TMP/remotes/$1.git"
}
make_bare svc-a
make_bare svc-b
make_bare svc-c

# Fixture workspace root: bootstrap.sh copy under scripts/ (its HERE
# resolves to the fixture root, so workspace.conf lives beside it).
make_root() { # <dir>
  mkdir -p "$1/scripts"
  cp "$BOOTSTRAP_SRC" "$1/scripts/bootstrap.sh"
  chmod +x "$1/scripts/bootstrap.sh"
}

# 1. Clone loop: each filled remote lands at its conf dir (incl. nested),
#    FILL and blank remotes skip without creating dirs, comments/blank
#    lines ignored, doctor absent is a note, no sabo block without sabo.
FIX="$TMP/ws-clone"; make_root "$FIX"
cat >"$FIX/scripts/workspace.conf" <<EOF
# comment line is ignored
svc-a|$TMP/remotes/svc-a.git

nested/svc-b|$TMP/remotes/svc-b.git
pending|FILL-not-configured-yet
emptyremote|
EOF
rc=0
bash "$FIX/scripts/bootstrap.sh" >"$TMP/clone.out" 2>"$TMP/clone.err" || rc=$?
eq "clone-exit" "$rc" "0"
has "clone-a-line" "$TMP/clone.out" "CLONE $TMP/remotes/svc-a.git -> svc-a"
has "clone-b-line" "$TMP/clone.out" "CLONE $TMP/remotes/svc-b.git -> nested/svc-b"
has "clone-skip-pending" "$TMP/clone.out" "SKIP  pending"
has "clone-skip-empty" "$TMP/clone.out" "SKIP  emptyremote"
eq "clone-a-content" "$(cat "$FIX/svc-a/svc-a.txt")" "svc-a content"
eq "clone-b-content" "$(cat "$FIX/nested/svc-b/svc-b.txt")" "svc-b content"
if [ -d "$FIX/svc-a/.git" ] && [ -d "$FIX/nested/svc-b/.git" ]; then ok "clone-git-dirs"; else bad "clone-git-dirs"; fi
if [ ! -e "$FIX/pending" ] && [ ! -e "$FIX/emptyremote" ]; then ok "clone-skips-no-dirs"; else bad "clone-skips-no-dirs"; fi
has "clone-doctor-absent-note" "$TMP/clone.out" "doctor.sh not present yet (skipping doctor)"
lacks "clone-no-sabo-block" "$TMP/clone.out" "sabo init plan"

# 2. Fetch loop: push a v2 commit to the bare remote; re-running
#    bootstrap FETCHes existing checkouts (no re-clone) and the new
#    commit is reachable as FETCH_HEAD in the svc-a clone.
printf 'svc-a v2\n' >"$TMP/src-svc-a/svc-a-v2.txt"
git -C "$TMP/src-svc-a" add -A
git -C "$TMP/src-svc-a" commit -qm "v2"
HEAD_A="$(git -C "$TMP/src-svc-a" rev-parse HEAD)"
BRANCH_A="$(git -C "$TMP/src-svc-a" branch --show-current)"
git -C "$TMP/src-svc-a" push -q "$TMP/remotes/svc-a.git" "HEAD:refs/heads/$BRANCH_A"
rc=0
bash "$FIX/scripts/bootstrap.sh" >"$TMP/fetch.out" 2>"$TMP/fetch.err" || rc=$?
eq "fetch-exit" "$rc" "0"
has "fetch-a-line" "$TMP/fetch.out" "FETCH svc-a"
has "fetch-b-line" "$TMP/fetch.out" "FETCH nested/svc-b"
has "fetch-skip-pending" "$TMP/fetch.out" "SKIP  pending"
lacks "fetch-no-clone" "$TMP/fetch.out" "CLONE"
eq "fetch-a-fetch-head" "$(git -C "$FIX/svc-a" rev-parse FETCH_HEAD)" "$HEAD_A"
eq "fetch-a-file-kept" "$(cat "$FIX/svc-a/svc-a.txt")" "svc-a content"

# 3. Warn-only hooks: stub doctor.sh (exit 3) and stub sabo (exit 5,
#    args logged) — bootstrap still exits 0, warns, continues, and the
#    sabo stub sees exactly `init --dir <root> --dry-run`.
FIX2="$TMP/ws-hooks"; make_root "$FIX2"
printf 'svc-a|%s\n' "$TMP/remotes/svc-a.git" >"$FIX2/scripts/workspace.conf"
cat >"$FIX2/scripts/doctor.sh" <<'EOF'
#!/usr/bin/env bash
echo "stub-doctor ran"
exit 3
EOF
cat >"$FIX2/scripts/sabo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${SABO_STUB_LOG:?}"
echo "stub-sabo ran"
exit 5
EOF
chmod +x "$FIX2/scripts/doctor.sh" "$FIX2/scripts/sabo"
rc=0
SABO_STUB_LOG="$FIX2/sabo-args.log" bash "$FIX2/scripts/bootstrap.sh" >"$TMP/hooks.out" 2>"$TMP/hooks.err" || rc=$?
eq "hooks-exit" "$rc" "0"
has "hooks-doctor-ran" "$TMP/hooks.out" "stub-doctor ran"
has "hooks-doctor-warn" "$TMP/hooks.out" "WARN: doctor.sh failed (continuing)"
has "hooks-sabo-ran" "$TMP/hooks.out" "stub-sabo ran"
has "hooks-sabo-warn" "$TMP/hooks.out" "WARN: sabo init dry-run failed (continuing)"
eq "hooks-sabo-args" "$(paste -sd' ' "$FIX2/sabo-args.log")" "init --dir $FIX2 --dry-run"
eq "hooks-cloned-content" "$(cat "$FIX2/svc-a/svc-a.txt")" "svc-a content"
eq "hooks-cloned-v2-file" "$(cat "$FIX2/svc-a/svc-a-v2.txt")" "svc-a v2"

# 3.5 CRLF conf: \r\n line endings must not leak \r into clone paths
#     (reviewer probe: rc=128 cloning a path ending in CR).
FIX4="$TMP/ws-crlf"; make_root "$FIX4"
printf '# crlf comment\r\nsvc-c|%s/remotes/svc-c.git\r\n' "$TMP" >"$FIX4/scripts/workspace.conf"
rc=0
bash "$FIX4/scripts/bootstrap.sh" >"$TMP/crlf.out" 2>"$TMP/crlf.err" || rc=$?
eq "crlf-exit" "$rc" "0"
eq "crlf-content" "$(cat "$FIX4/svc-c/svc-c.txt")" "svc-c content"
if [ -e "$FIX4/"$"svc-c\r" ]; then bad "crlf-no-cr-dir"; else ok "crlf-no-cr-dir"; fi

# 4. Missing workspace.conf: exit 1, ERROR naming the expected path.
FIX3="$TMP/ws-noconf"; make_root "$FIX3"
rc=0
bash "$FIX3/scripts/bootstrap.sh" >"$TMP/noconf.out" 2>"$TMP/noconf.err" || rc=$?
eq "missing-conf-exit" "$rc" "1"
has "missing-conf-err" "$TMP/noconf.err" "ERROR: $FIX3/scripts/workspace.conf not found."

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
