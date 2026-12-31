#!/usr/bin/env bash
# Offline tests for scripts/exec-user-setup.sh (sonnet-audit-2 P2-6a):
# stub admin binaries (groupadd/useradd/usermod/chgrp/chmod/mkdir/getent/
# id/sudo) log invocations; nothing real is created or chgrp'd. The sudo
# stub is an identity exec (applies VAR=val assignments, exports
# STUB_UID=0 to simulate the privilege the real sudo would grant).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$HERE/exec-user-setup.sh"

TMP="$(mktemp -d /tmp/exec-user-setup-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

mkdir -p "$TMP/bin" "$TMP/repo1/sub" "$TMP/repo1/.git/objects/pack"
printf 'x\n' >"$TMP/repo1/sub/file.txt"
printf 'pack\n' >"$TMP/repo1/.git/objects/pack/p1.pack"
mkdir -p "$TMP/repo1/.opencode-exec"
printf 'secret-ledger\n' >"$TMP/repo1/.opencode-exec/review-outcomes.tsv"
mkdir -p "$TMP/repo1/sub/.opencode-exec"
printf 'nested\n' >"$TMP/repo1/sub/.opencode-exec/ledger.txt"
chmod 640 "$TMP/repo1/sub/file.txt"
chmod 600 "$TMP/repo1/.opencode-exec/review-outcomes.tsv"
chmod 444 "$TMP/repo1/.git/objects/pack/p1.pack"
REAL_CHMOD="$(type -P chmod)"; export REAL_CHMOD
REAL_MKDIR="$(type -P mkdir)"
export STUB_LOG="$TMP/stub.log"

for _tool in groupadd useradd usermod chgrp mkdir; do
  cat >"$TMP/bin/$_tool" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >>"${STUB_LOG:?missing STUB_LOG}"
exit 0
EOF
  chmod +x "$TMP/bin/$_tool"
done
cat >"$TMP/bin/chmod" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename "$0")" "$*" >>"${STUB_LOG:?missing STUB_LOG}"
if [ "${STUB_CHMOD_REAL:-0}" = "1" ]; then
  "${REAL_CHMOD:?missing REAL_CHMOD}" "$@" 2>/dev/null || true
fi
exit 0
EOF
chmod +x "$TMP/bin/chmod"
cat >"$TMP/bin/getent" <<'EOF'
#!/usr/bin/env bash
printf 'getent %s\n' "$*" >>"${STUB_LOG:?missing STUB_LOG}"
if [ "${1:-}" = "group" ] && [ "${STUB_GROUP_EXISTS:-0}" = "1" ]; then
  printf '%s:x:99001:\n' "${2:-sabo-exec}"
  exit 0
fi
exit 2
EOF
cat >"$TMP/bin/id" <<'EOF'
#!/usr/bin/env bash
printf 'id %s\n' "$*" >>"${STUB_LOG:?missing STUB_LOG}"
case "${1:-}" in
  -u)
    if [ "$#" -ge 2 ]; then
      [ "${2:-}" = "${STUB_SANDBOX_USER:-sabo-exec}" ] && { printf '%s\n' "${STUB_SANDBOX_UID:-99001}"; exit 0; }
      exit 1
    fi
    printf '%s\n' "${STUB_UID:-0}"
    ;;
  -un) printf '%s\n' "${STUB_INVOKER:-tester}" ;;
  -nG) printf '%s\n' "${STUB_GROUPS:-tester}" ;;
  *) [ "${STUB_USER_EXISTS:-0}" = "1" ] ;;
esac
EOF
cat >"$TMP/bin/sudo" <<'EOF'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"${STUB_LOG:?missing STUB_LOG}"
[ "${1:-}" = "-n" ] && shift
while case "${1:-}" in *=*) true ;; *) false ;; esac; do
  export "$1"
  shift
done
export STUB_UID=0
exec "$@"
EOF
chmod +x "$TMP/bin/getent" "$TMP/bin/id" "$TMP/bin/sudo"
export PATH="$TMP/bin:$PATH"
export EXEC_RUNTIME_ROOT="$TMP/runtime"

run_setup() { # <out-prefix> [args...]: sets setup_rc, out at $TMP/<prefix>.out
  local _prefix="$1"; shift
  setup_rc=0
  bash "$SETUP_SCRIPT" "$@" >"$TMP/$_prefix.out" 2>"$TMP/$_prefix.err" || setup_rc=$?
}

# 1. Dry-run fresh: plan lines only, zero mutation-stub calls.
export STUB_UID=0 STUB_GROUP_EXISTS=0 STUB_USER_EXISTS=0 STUB_GROUPS="tester" STUB_INVOKER="tester"
: >"$STUB_LOG"
run_setup dry --dry-run --repo "$TMP/repo1"
if [ "$setup_rc" -eq 0 ] && grep -qF 'plan:' "$TMP/dry.out" \
    && grep -qF 'groupadd sabo-exec' "$TMP/dry.out" \
    && grep -qF 'useradd --system' "$TMP/dry.out" \
    && grep -qF 'usermod -aG sabo-exec tester' "$TMP/dry.out" \
    && grep -qF "mkdir -p $TMP/runtime" "$TMP/dry.out" \
    && grep -qF 'state trees pruned' "$TMP/dry.out" \
    && ! grep -qE '^(groupadd|useradd|usermod|chgrp|chmod|mkdir) ' "$STUB_LOG"; then
  ok "setup-dry-run-plans-no-mutations"
else
  bad "setup-dry-run-plans-no-mutations rc=$setup_rc"; cat "$TMP/dry.out" "$TMP/dry.err" "$STUB_LOG"
fi

# 2. Apply fresh: full guarded sequence executes (stubs log).
: >"$STUB_LOG"
run_setup apply --repo "$TMP/repo1"
if [ "$setup_rc" -eq 0 ] \
    && grep -qE '^groupadd sabo-exec$' "$STUB_LOG" \
    && grep -qE '^useradd --system --no-create-home --shell /usr/sbin/nologin --gid sabo-exec sabo-exec$' "$STUB_LOG" \
    && grep -qE '^usermod -aG sabo-exec tester$' "$STUB_LOG" \
    && grep -qF "mkdir -p $TMP/runtime" "$STUB_LOG" \
    && grep -qE "^chgrp sabo-exec $TMP/runtime\$" "$STUB_LOG" \
    && grep -qE "^chmod 2770 $TMP/runtime\$" "$STUB_LOG" \
    && grep -qE '^chgrp -h sabo-exec ' "$STUB_LOG" \
    && grep -qF "$TMP/repo1/sub/file.txt" "$STUB_LOG" \
    && ! grep -E '^(chgrp|chmod) ' "$STUB_LOG" | grep -qF "$TMP/repo1/.opencode-exec/" \
    && grep -qF 'chmod g+rw,g+s' "$STUB_LOG" \
    && grep -qF 'chmod g+w' "$STUB_LOG" \
    && ! grep -E '^chmod g\+w ' "$STUB_LOG" | grep -qF 'p1.pack'; then
  ok "setup-apply-fresh-sequence-pack-excluded"
else
  bad "setup-apply-fresh-sequence-pack-excluded rc=$setup_rc"; cat "$TMP/apply.out" "$TMP/apply.err" "$STUB_LOG"
fi

# 2b. Real-chmod variant: modes change only outside pruned state trees
# and pack files (chgrp stays logging-stub: sabo-exec group need not exist).
export STUB_CHMOD_REAL=1 STUB_GROUP_EXISTS=0 STUB_USER_EXISTS=0 STUB_GROUPS="tester"
: >"$STUB_LOG"
run_setup realmodes --repo "$TMP/repo1"
_fmode="$(stat -c %a "$TMP/repo1/sub/file.txt")"
_omode="$(stat -c %a "$TMP/repo1/.opencode-exec/review-outcomes.tsv")"
_pmode="$(stat -c %a "$TMP/repo1/.git/objects/pack/p1.pack")"
if [ "$setup_rc" -eq 0 ] && [ "$_fmode" = "660" ] && [ "$_omode" = "600" ] && [ "$_pmode" = "444" ]; then
  ok "setup-real-modes-prune-and-pack-excluded"
else
  bad "setup-real-modes-prune-and-pack-excluded rc=$setup_rc file=$_fmode outcomes=$_omode pack=$_pmode"; cat "$TMP/realmodes.err" "$STUB_LOG"
fi
export STUB_CHMOD_REAL=0

# 2c. Trailing-slash regression: --repo dir/ must still prune the root
# state tree (canonicalization before prune-pattern construction).
export STUB_GROUP_EXISTS=0 STUB_USER_EXISTS=0 STUB_GROUPS="tester"
: >"$STUB_LOG"
run_setup trailslash --repo "$TMP/repo1/"
if [ "$setup_rc" -eq 0 ] \
    && grep -qE '^chmod g\+w ' "$STUB_LOG" \
    && grep -qF "$TMP/repo1/sub/file.txt" "$STUB_LOG" \
    && ! grep -E '^(chgrp|chmod) ' "$STUB_LOG" | grep -qF "$TMP/repo1/.opencode-exec/"; then
  ok "setup-trailing-slash-still-prunes"
else
  bad "setup-trailing-slash-still-prunes rc=$setup_rc"; cat "$TMP/trailslash.err" "$STUB_LOG"
fi
# 2d. Nested same-name dir is NOT pruned (root-exact prune only): the
# nested ledger gets the normal group passes.
: >"$STUB_LOG"
run_setup nested --repo "$TMP/repo1"
if [ "$setup_rc" -eq 0 ] && grep -E '^chmod g\+w ' "$STUB_LOG" | grep -qF 'sub/.opencode-exec/ledger.txt'; then
  ok "setup-nested-state-name-not-pruned"
else
  bad "setup-nested-state-name-not-pruned rc=$setup_rc"; cat "$TMP/nested.err" "$STUB_LOG"
fi

# 3. Apply when group/user/membership already exist: no create calls.
export STUB_GROUP_EXISTS=1 STUB_USER_EXISTS=1 STUB_GROUPS="tester sabo-exec"
: >"$STUB_LOG"
run_setup again --repo "$TMP/repo1"
if [ "$setup_rc" -eq 0 ] \
    && ! grep -qE '^groupadd ' "$STUB_LOG" \
    && ! grep -qE '^useradd ' "$STUB_LOG" \
    && ! grep -qE '^usermod ' "$STUB_LOG" \
    && grep -qF "mkdir -p $TMP/runtime" "$STUB_LOG"; then
  ok "setup-apply-idempotent-no-creates"
else
  bad "setup-apply-idempotent-no-creates rc=$setup_rc"; cat "$TMP/again.out" "$TMP/again.err" "$STUB_LOG"
fi
export STUB_GROUP_EXISTS=0 STUB_USER_EXISTS=0 STUB_GROUPS="tester"

# 4. Usage errors exit 2.
run_setup usage1 --bogus
_u1=$setup_rc
run_setup usage2 --repo
_u2=$setup_rc
if [ "$_u1" -eq 2 ] && [ "$_u2" -eq 2 ]; then
  ok "setup-usage-exit2"
else
  bad "setup-usage-exit2 [$_u1 $_u2]"
fi

# 5. Non-root invoker: sudo re-exec pass-through carries the invoker.
export STUB_UID=1000 STUB_INVOKER="tester"
: >"$STUB_LOG"
run_setup sudoed --dry-run --repo "$TMP/repo1"
if [ "$setup_rc" -eq 0 ] \
    && grep -qF 'sudo -n SABO_SETUP_INVOKER=tester SABO_SETUP_REEXEC=1' "$STUB_LOG" \
    && grep -qF 'usermod -aG sabo-exec tester' "$TMP/sudoed.out"; then
  ok "setup-sudo-reexec-invoker-passthrough"
else
  bad "setup-sudo-reexec-invoker-passthrough rc=$setup_rc"; cat "$TMP/sudoed.out" "$TMP/sudoed.err" "$STUB_LOG"
fi
export STUB_UID=0

# --- Egress firewall (P2-7): stateful iptables/nft stubs. ---
"$REAL_MKDIR" -p "$TMP/bin-egress"
cat >"$TMP/bin-egress/iptables" <<'EOF'
#!/usr/bin/env bash
printf 'iptables %s\n' "$*" >>"${STUB_LOG:?missing STUB_LOG}"
_state="${FAKE_IPT_STATE:?missing FAKE_IPT_STATE}"
case "${1:-}" in
  -L)
    if [ "${2:-}" = "OUTPUT" ]; then exit 0; fi
    [ -f "$_state.chain" ] ;;
  -N) : >"$_state.chain" ;;
  -F) [ -f "$_state.chain" ] ;;
  -X) rm -f "$_state.chain" ;;
  -A) [ -f "$_state.chain" ] ;;
  -I) [ -f "$_state.chain" ] && echo jump >>"$_state.jump" ;;
  -C) [ -s "$_state.jump" ] ;;
  -D) [ -s "$_state.jump" ] && : >"$_state.jump" ;;
  -S)
    [ -f "$_state.chain" ] && {
      echo "-N SABO-EGRESS"
      echo "-A SABO-EGRESS -o lo -j RETURN"
      echo "-A SABO-EGRESS -m owner --uid-owner ${FAKE_SANDBOX_UID:-99001} -j DROP"
    } ;;
  *) exit 1 ;;
esac
EOF
cat >"$TMP/bin-egress/nft" <<'EOF'
#!/usr/bin/env bash
printf 'nft %s\n' "$*" >>"${STUB_LOG:?missing STUB_LOG}"
_state="${FAKE_NFT_STATE:?missing FAKE_NFT_STATE}"
case "$*" in
  "list ruleset") exit 0 ;;
  "list table inet sabo_egress") [ -f "$_state.table" ] ;;
  "add table inet sabo_egress") : >"$_state.table" ;;
  "add chain inet sabo_egress output "*) [ -f "$_state.table" ] ;;
  "add rule inet sabo_egress output "*) [ -f "$_state.table" ] ;;
  "delete table inet sabo_egress") [ -f "$_state.table" ] && rm -f "$_state.table" ;;
  *) exit 1 ;;
esac
EOF
"$REAL_CHMOD" +x "$TMP/bin-egress/iptables" "$TMP/bin-egress/nft"
export PATH="$TMP/bin-egress:$PATH"
export FAKE_IPT_STATE="$TMP/ipt-state" FAKE_NFT_STATE="$TMP/nft-state"
export STUB_UID=0 STUB_GROUP_EXISTS=1 STUB_USER_EXISTS=1 STUB_GROUPS="tester sabo-exec"

# 6. Egress install (iptables): chain flush/create + rules + single jump.
rm -f "$FAKE_IPT_STATE.chain" "$FAKE_IPT_STATE.jump"
: >"$STUB_LOG"
SABO_EGRESS_MECHANISM=iptables run_setup egress1 --egress
if [ "$setup_rc" -eq 0 ] \
    && grep -qE '^iptables -N SABO-EGRESS$' "$STUB_LOG" \
    && grep -qF 'iptables -A SABO-EGRESS -o lo -j RETURN' "$STUB_LOG" \
    && grep -qF 'iptables -A SABO-EGRESS -m owner --uid-owner 99001 -j DROP' "$STUB_LOG" \
    && grep -qE '^iptables -I OUTPUT 1 -j SABO-EGRESS$' "$STUB_LOG"; then
  ok "setup-egress-iptables-install"
else
  bad "setup-egress-iptables-install rc=$setup_rc"; cat "$TMP/egress1.out" "$TMP/egress1.err" "$STUB_LOG"
fi
# 7. Second install: flush/rebuild, no duplicate OUTPUT jump.
SABO_EGRESS_MECHANISM=iptables run_setup egress2 --egress
if [ "$setup_rc" -eq 0 ] && grep -qE '^iptables -F SABO-EGRESS$' "$STUB_LOG" \
    && [ "$(grep -cE '^iptables -I OUTPUT' "$STUB_LOG")" -eq 1 ]; then
  ok "setup-egress-iptables-idempotent"
else
  bad "setup-egress-iptables-idempotent rc=$setup_rc"; cat "$TMP/egress2.out" "$TMP/egress2.err" "$STUB_LOG"
fi
# 8. Teardown: jump deleted, chain flushed+removed; second teardown no-op.
SABO_EGRESS_MECHANISM=iptables run_setup egressrm --egress-remove
if [ "$setup_rc" -eq 0 ] && grep -qE '^iptables -D OUTPUT -j SABO-EGRESS$' "$STUB_LOG" \
    && grep -qE '^iptables -X SABO-EGRESS$' "$STUB_LOG" \
    && [ ! -f "$FAKE_IPT_STATE.chain" ]; then
  ok "setup-egress-iptables-remove"
else
  bad "setup-egress-iptables-remove rc=$setup_rc"; cat "$TMP/egressrm.out" "$TMP/egressrm.err" "$STUB_LOG"
fi
_lines_before="$(grep -cE '^iptables -(D|F|X) ' "$STUB_LOG")"
SABO_EGRESS_MECHANISM=iptables run_setup egressrm2 --egress-remove
if [ "$setup_rc" -eq 0 ] && [ "$(grep -cE '^iptables -(D|F|X) ' "$STUB_LOG")" = "$_lines_before" ]; then
  ok "setup-egress-remove-idempotent-absent"
else
  bad "setup-egress-remove-idempotent-absent rc=$setup_rc"; cat "$TMP/egressrm2.err" "$STUB_LOG"
fi
# 9. Dry-run --egress: plan lines, zero mutating calls.
: >"$STUB_LOG"
SABO_EGRESS_MECHANISM=iptables run_setup egressdry --dry-run --egress
if [ "$setup_rc" -eq 0 ] && grep -qF 'SABO-EGRESS' "$TMP/egressdry.out" \
    && ! grep -qE '^iptables -(N|F|A|I|D|X) ' "$STUB_LOG"; then
  ok "setup-egress-dry-run-no-mutations"
else
  bad "setup-egress-dry-run-no-mutations rc=$setup_rc"; cat "$TMP/egressdry.out" "$TMP/egressdry.err" "$STUB_LOG"
fi
# 10. nft mechanism install + remove.
rm -f "$FAKE_NFT_STATE.table"
: >"$STUB_LOG"
SABO_EGRESS_MECHANISM=nft run_setup egressnft --egress
if [ "$setup_rc" -eq 0 ] \
    && grep -qF 'nft add table inet sabo_egress' "$STUB_LOG" \
    && grep -qF 'input placeholder' /dev/null 2>/dev/null; then :; fi
if [ "$setup_rc" -eq 0 ] \
    && grep -qF 'nft add table inet sabo_egress' "$STUB_LOG" \
    && grep -qF 'nft add chain inet sabo_egress output' "$STUB_LOG" \
    && grep -qF 'nft add rule inet sabo_egress output meta skuid 99001 drop' "$STUB_LOG"; then
  ok "setup-egress-nft-install"
else
  bad "setup-egress-nft-install rc=$setup_rc"; cat "$TMP/egressnft.out" "$TMP/egressnft.err" "$STUB_LOG"
fi
SABO_EGRESS_MECHANISM=nft run_setup egressnftrm --egress-remove
if [ "$setup_rc" -eq 0 ] && grep -qF 'nft delete table inet sabo_egress' "$STUB_LOG" && [ ! -f "$FAKE_NFT_STATE.table" ]; then
  ok "setup-egress-nft-remove"
else
  bad "setup-egress-nft-remove rc=$setup_rc"; cat "$TMP/egressnftrm.err" "$STUB_LOG"
fi
# 11. No tooling (auto-detect, stub-less PATH): die64 naming the requirement.
setup_rc=0
env -i PATH="$TMP/bin:/usr/bin:/bin" STUB_LOG="$STUB_LOG" STUB_UID=0 /usr/bin/bash "$SETUP_SCRIPT" --egress >"$TMP/egressnone.out" 2>"$TMP/egressnone.err" || setup_rc=$?
if [ "$setup_rc" -eq 64 ] && grep -qiF 'no egress firewall tooling' "$TMP/egressnone.err"; then
  ok "setup-egress-no-tooling-die64"
else
  bad "setup-egress-no-tooling-die64 rc=$setup_rc"; cat "$TMP/egressnone.err"
fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
