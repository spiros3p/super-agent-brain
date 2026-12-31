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

# --- Egress firewall (P2-7): state-machine iptables stub + nft stub. ---
# iptables stub models REAL semantics over $FAKE_IPT_STATE.d/: one file
# per chain (rule lines), one jumps file (ordered jump target names).
# -E rename rewrites jump references (kernel behavior the swap relies on).
"$REAL_MKDIR" -p "$TMP/bin-egress"
cat >"$TMP/bin-egress/iptables" <<'EOF'
#!/usr/bin/env bash
printf 'iptables %s\n' "$*" >>"${STUB_LOG:?missing STUB_LOG}"
_d="${FAKE_IPT_STATE:?missing FAKE_IPT_STATE}.d"
case "${1:-}" in
  -L)
    if [ "${2:-}" = "OUTPUT" ]; then exit 0; fi
    [ -f "$_d/chain.$2" ] ;;
  -N)
    [ -f "$_d/chain.$2" ] && exit 1
    : >"$_d/chain.$2" ;;
  -F)
    [ -f "$_d/chain.$2" ] && : >"$_d/chain.$2" ;;
  -X)
    [ -f "$_d/chain.$2" ] || exit 1
    grep -qx "${2:-}" "$_d/jumps" 2>/dev/null && exit 1
    rm -f "$_d/chain.$2" ;;
  -A)
    [ "${SABO_STUB_FAIL_DROP:-0}" = "1" ] && case "$*" in *DROP*) exit 1 ;; esac
    [ -f "$_d/chain.$2" ] || exit 1
    _chain="$2"; shift 2
    printf '%s\n' "$*" >>"$_d/chain.$_chain" ;;
  -I)
    [ -f "$_d/chain.${5:-}" ] || exit 1
    { printf '%s\n' "${5:-}"; cat "$_d/jumps" 2>/dev/null; } >"$_d/jumps.tmp"
    mv "$_d/jumps.tmp" "$_d/jumps" ;;
  -D)
    grep -qx "${4:-}" "$_d/jumps" 2>/dev/null || exit 1
    awk -v t="${4:-}" 'BEGIN{d=0} !d && $0==t {d=1; next} {print}' "$_d/jumps" >"$_d/jumps.tmp"
    mv "$_d/jumps.tmp" "$_d/jumps" ;;
  -C) grep -qx "${4:-}" "$_d/jumps" 2>/dev/null ;;
  -E)
    [ -f "$_d/chain.${2:-}" ] || exit 1
    [ -f "$_d/chain.${3:-}" ] && exit 1
    mv "$_d/chain.$2" "$_d/chain.$3"
    [ -f "$_d/jumps" ] && sed -i "s/^${2:-}$/${3:-}/" "$_d/jumps" ;;
  -S)
    [ -f "$_d/chain.$2" ] || exit 1
    echo "-N $2"
    while IFS= read -r _r; do echo "-A $2 $_r"; done <"$_d/chain.$2" ;;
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
  "-c -f "*) [ "${FAKE_NFT_FAIL_CHECK:-0}" = "1" ] && exit 1; exit 0 ;;
  "-f "*) [ "${FAKE_NFT_FAIL_APPLY:-0}" = "1" ] && exit 1; : >"$_state.table" ;;
  "delete table inet sabo_egress") [ -f "$_state.table" ] && rm -f "$_state.table" ;;
  *) exit 1 ;;
esac
EOF
"$REAL_CHMOD" +x "$TMP/bin-egress/iptables" "$TMP/bin-egress/nft"
export PATH="$TMP/bin-egress:$PATH"
export FAKE_IPT_STATE="$TMP/ipt-state" FAKE_NFT_STATE="$TMP/nft-state"
export STUB_UID=0 STUB_GROUP_EXISTS=1 STUB_USER_EXISTS=1 STUB_GROUPS="tester sabo-exec"
IPTD="$FAKE_IPT_STATE.d"
ipt_reset() { rm -rf "$IPTD"; "$REAL_MKDIR" -p "$IPTD"; : >"$IPTD/jumps"; }
ipt_seed_chain() { # <chain>: canonical-correct rule lines
  printf '%s\n' "-o lo -j RETURN" "-m owner --uid-owner 99001 -j DROP" >"$IPTD/chain.$1"
}
ipt_assert_canonical() {
  [ -f "$IPTD/chain.SABO-EGRESS" ] || return 1
  [ "$(cat "$IPTD/jumps" 2>/dev/null)" = "SABO-EGRESS" ] || return 1
  [ "$(ls "$IPTD"/chain.* 2>/dev/null | wc -l)" -eq 1 ] || return 1
  [ "$(grep -c . "$IPTD/chain.SABO-EGRESS")" -eq 2 ] || return 1
  grep -qF -- "-o lo -j RETURN" "$IPTD/chain.SABO-EGRESS" || return 1
  grep -qF -- "--uid-owner 99001 -j DROP" "$IPTD/chain.SABO-EGRESS" || return 1
}
ipt_assert_clean() {
  { [ ! -e "$IPTD/jumps" ] || [ ! -s "$IPTD/jumps" ]; } || return 1
  [ -z "$(ls "$IPTD"/chain.* 2>/dev/null)" ] || return 1
}

# 6a. Fresh install -> canonical final state, exactly one jump.
ipt_reset
: >"$STUB_LOG"
SABO_EGRESS_MECHANISM=iptables run_setup egress1 --egress
if [ "$setup_rc" -eq 0 ] && ipt_assert_canonical \
    && grep -qE '^iptables -I OUTPUT 1 -j SABO-EGRESS-NEW$' "$STUB_LOG" \
    && grep -qE '^iptables -E SABO-EGRESS-NEW SABO-EGRESS$' "$STUB_LOG" \
    && ! grep -qE '^iptables -D OUTPUT' "$STUB_LOG"; then
  ok "setup-egress-fresh-install-canonical-state"
else
  bad "setup-egress-fresh-install-canonical-state rc=$setup_rc"; cat "$TMP/egress1.out" "$TMP/egress1.err" "$STUB_LOG"; ls "$IPTD"; cat "$IPTD/jumps" 2>/dev/null
fi
# 6b. Reinstall over canonical -> same final state (no duplicates/leftovers).
SABO_EGRESS_MECHANISM=iptables run_setup egress2 --egress
if [ "$setup_rc" -eq 0 ] && ipt_assert_canonical; then
  ok "setup-egress-reinstall-canonical-state"
else
  bad "setup-egress-reinstall-canonical-state rc=$setup_rc"; cat "$TMP/egress2.out" "$TMP/egress2.err" "$STUB_LOG"; ls "$IPTD"; cat "$IPTD/jumps" 2>/dev/null
fi
# 6b2. Duplicate canonical jumps (manual/prior failed state): install's
# other-jump deletion loops until none remain, else -X would die64.
ipt_reset
ipt_seed_chain SABO-EGRESS
printf '%s\n%s\n' "SABO-EGRESS" "SABO-EGRESS" >"$IPTD/jumps"
SABO_EGRESS_MECHANISM=iptables run_setup egressdup --egress
if [ "$setup_rc" -eq 0 ] && ipt_assert_canonical \
    && [ "$(grep -cE '^iptables -D OUTPUT -j SABO-EGRESS$' "$STUB_LOG")" -ge 2 ]; then
  ok "setup-egress-duplicate-jumps-removed"
else
  bad "setup-egress-duplicate-jumps-removed rc=$setup_rc"; cat "$TMP/egressdup.out" "$TMP/egressdup.err" "$STUB_LOG"; ls "$IPTD"; cat "$IPTD/jumps" 2>/dev/null
fi
# 6c. Recovery from shadow-only state (NEW jumped, no canonical).
ipt_reset
ipt_seed_chain SABO-EGRESS-NEW
printf '%s\n' "SABO-EGRESS-NEW" >"$IPTD/jumps"
SABO_EGRESS_MECHANISM=iptables run_setup egress3 --egress
if [ "$setup_rc" -eq 0 ] && ipt_assert_canonical; then
  ok "setup-egress-recovery-shadow-only"
else
  bad "setup-egress-recovery-shadow-only rc=$setup_rc"; cat "$TMP/egress3.out" "$TMP/egress3.err" "$STUB_LOG"; ls "$IPTD"; cat "$IPTD/jumps" 2>/dev/null
fi
# 6d. Recovery from canonical+shadow both jumped.
ipt_reset
ipt_seed_chain SABO-EGRESS
ipt_seed_chain SABO-EGRESS-NEW
printf '%s\n%s\n' "SABO-EGRESS-NEW" "SABO-EGRESS" >"$IPTD/jumps"
SABO_EGRESS_MECHANISM=iptables run_setup egress4 --egress
if [ "$setup_rc" -eq 0 ] && ipt_assert_canonical; then
  ok "setup-egress-recovery-both-jumped"
else
  bad "setup-egress-recovery-both-jumped rc=$setup_rc"; cat "$TMP/egress4.out" "$TMP/egress4.err" "$STUB_LOG"; ls "$IPTD"; cat "$IPTD/jumps" 2>/dev/null
fi
# 6e. Build failure from canonical state -> die64 AND state byte-identical.
ipt_reset
ipt_seed_chain SABO-EGRESS
printf '%s\n' "SABO-EGRESS" >"$IPTD/jumps"
"$REAL_MKDIR" -p "$TMP/ipt-snap"; cp -r "$IPTD/." "$TMP/ipt-snap/"
SABO_STUB_FAIL_DROP=1 SABO_EGRESS_MECHANISM=iptables run_setup egressfail --egress
if [ "$setup_rc" -eq 64 ] && diff -r "$TMP/ipt-snap" "$IPTD" >/dev/null 2>&1; then
  ok "setup-egress-build-failure-canonical-untouched"
else
  bad "setup-egress-build-failure-canonical-untouched rc=$setup_rc"; cat "$TMP/egressfail.out" "$TMP/egressfail.err" "$STUB_LOG"; diff -r "$TMP/ipt-snap" "$IPTD" 2>&1 | head
fi
export SABO_STUB_FAIL_DROP=0
# 6f. Teardown from canonical -> clean; second teardown idempotent rc0.
ipt_reset
ipt_seed_chain SABO-EGRESS
printf '%s\n' "SABO-EGRESS" >"$IPTD/jumps"
SABO_EGRESS_MECHANISM=iptables run_setup egressrm --egress-remove
if [ "$setup_rc" -eq 0 ] && ipt_assert_clean; then
  ok "setup-egress-teardown-canonical-clean"
else
  bad "setup-egress-teardown-canonical-clean rc=$setup_rc"; cat "$TMP/egressrm.out" "$TMP/egressrm.err" "$STUB_LOG"; ls "$IPTD" 2>/dev/null; cat "$IPTD/jumps" 2>/dev/null
fi
SABO_EGRESS_MECHANISM=iptables run_setup egressrm2 --egress-remove
if [ "$setup_rc" -eq 0 ] && ipt_assert_clean; then
  ok "setup-egress-teardown-idempotent-absent"
else
  bad "setup-egress-teardown-idempotent-absent rc=$setup_rc"; cat "$TMP/egressrm2.err" "$STUB_LOG"
fi
# 6g. Teardown from shadow-only state -> clean.
ipt_reset
ipt_seed_chain SABO-EGRESS-TMP
printf '%s\n' "SABO-EGRESS-TMP" >"$IPTD/jumps"
SABO_EGRESS_MECHANISM=iptables run_setup egressrm3 --egress-remove
if [ "$setup_rc" -eq 0 ] && ipt_assert_clean; then
  ok "setup-egress-teardown-shadow-only-clean"
else
  bad "setup-egress-teardown-shadow-only-clean rc=$setup_rc"; cat "$TMP/egressrm3.err" "$STUB_LOG"; ls "$IPTD" 2>/dev/null
fi
# 9. Dry-run --egress: plan lines, zero mutating calls.
ipt_reset
: >"$STUB_LOG"
SABO_EGRESS_MECHANISM=iptables run_setup egressdry --dry-run --egress
if [ "$setup_rc" -eq 0 ] && grep -qF 'SABO-EGRESS-NEW' "$TMP/egressdry.out" \
    && ! grep -qE '^iptables -(N|F|A|I|D|X|E) ' "$STUB_LOG"; then
  ok "setup-egress-dry-run-no-mutations"
else
  bad "setup-egress-dry-run-no-mutations rc=$setup_rc"; cat "$TMP/egressdry.out" "$TMP/egressdry.err" "$STUB_LOG"
fi
# 10. nft transactional install: -c check then single -f apply, no delete/flush calls.
rm -f "$FAKE_NFT_STATE.table"
: >"$STUB_LOG"
SABO_EGRESS_MECHANISM=nft run_setup egressnft --egress
if [ "$setup_rc" -eq 0 ] \
    && grep -qE '^nft -c -f ' "$STUB_LOG" \
    && grep -qE '^nft -f ' "$STUB_LOG" \
    && ! grep -qE '^nft (add|delete|flush)' "$STUB_LOG" \
    && [ -f "$FAKE_NFT_STATE.table" ]; then
  ok "setup-egress-nft-transactional-install"
else
  bad "setup-egress-nft-transactional-install rc=$setup_rc"; cat "$TMP/egressnft.out" "$TMP/egressnft.err" "$STUB_LOG"
fi
# 10b. nft second install: check+apply again, still no separate delete.
SABO_EGRESS_MECHANISM=nft run_setup egressnft2 --egress
if [ "$setup_rc" -eq 0 ] && ! grep -qE '^nft delete' "$STUB_LOG" && [ -f "$FAKE_NFT_STATE.table" ]; then
  ok "setup-egress-nft-reinstall-single-apply"
else
  bad "setup-egress-nft-reinstall-single-apply rc=$setup_rc"; cat "$TMP/egressnft2.err" "$STUB_LOG"
fi
# 10c. nft apply failure: dies 64, check ran before apply, live table untouched (no delete).
FAKE_NFT_FAIL_APPLY=1 SABO_EGRESS_MECHANISM=nft run_setup egressnftfail --egress
if [ "$setup_rc" -eq 64 ] && grep -qE '^nft -c -f ' "$STUB_LOG" \
    && ! grep -qE '^nft delete' "$STUB_LOG" && [ -f "$FAKE_NFT_STATE.table" ]; then
  ok "setup-egress-nft-apply-failure-keeps-live-table"
else
  bad "setup-egress-nft-apply-failure-keeps-live-table rc=$setup_rc"; cat "$TMP/egressnftfail.out" "$TMP/egressnftfail.err" "$STUB_LOG"
fi
export FAKE_NFT_FAIL_APPLY=0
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
