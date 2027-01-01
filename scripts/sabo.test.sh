#!/usr/bin/env bash
# Offline tests for scripts/sabo: version/help/exit codes, init/doctor
# passthrough, and ROOT resolution through a symlink.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SABO="$HERE/sabo"
ROOT="$(dirname "$HERE")"
VERSION_FILE="$ROOT/VERSION"

TMP="$(mktemp -d /tmp/sabo-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}
assert_present() { # <name> <needle> <file>
  if grep -qF -- "$2" "$3"; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s (missing expected string)\n' "$1"; fi
}

EXPECTED_VERSION="$(head -n 1 "$VERSION_FILE")"

# version: output == VERSION file (trimmed single line), exit 0.
rc=0
OUT="$(bash "$SABO" version 2>"$TMP/err")" || rc=$?
check version-exit "$rc" "0"
check version-output "$OUT" "$EXPECTED_VERSION"

# help / -h / --help: exit 0, usage on stdout naming every subcommand.
for flag in help -h --help; do
  rc=0
  bash "$SABO" "$flag" >"$TMP/help.out" 2>"$TMP/help.err" || rc=$?
  check "help-$flag-exit" "$rc" "0"
  assert_present "help-$flag-init" "init" "$TMP/help.out"
  assert_present "help-$flag-doctor" "doctor" "$TMP/help.out"
  assert_present "help-$flag-version" "version" "$TMP/help.out"
  assert_present "help-$flag-install" "ln -s" "$TMP/help.out"
done

# no args: usage to stderr, exit 2.
rc=0
bash "$SABO" >"$TMP/noargs.out" 2>"$TMP/noargs.err" || rc=$?
check noargs-exit "$rc" "2"
assert_present noargs-usage-stderr "Usage: sabo" "$TMP/noargs.err"

# unknown subcommand: usage to stderr naming the bad arg, exit 2.
rc=0
bash "$SABO" frobnicate >"$TMP/unknown.out" 2>"$TMP/unknown.err" || rc=$?
check unknown-exit "$rc" "2"
assert_present unknown-names-arg "frobnicate" "$TMP/unknown.err"
assert_present unknown-usage-stderr "Usage: sabo" "$TMP/unknown.err"

# doctor passthrough: sabo doctor --json parses with checks/summary keys.
rc=0
bash "$SABO" doctor --json >"$TMP/doctor.json" 2>"$TMP/doctor.err" || rc=$?
if python3 - "$TMP/doctor.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
assert "checks" in data, "missing checks key"
assert "summary" in data, "missing summary key"
assert isinstance(data["checks"], list)
for key in ("pass", "fail", "warn"):
    assert key in data["summary"], f"missing summary.{key}"
PY
then
  pass=$((pass+1)); printf 'ok   %s\n' "doctor-json-parses"
else
  fail=$((fail+1)); printf 'FAIL %s\n' "doctor-json-parses"
fi

# init (sabo.py): one git child; writes sabo.toml + state DB; re-init refuses.
FIX="$TMP/ws"
mkdir -p "$FIX/svc"
git init -q "$FIX/svc"
printf '{"scripts":{"test":"x"}}\n' >"$FIX/svc/package.json"
rc=0
bash "$SABO" init --dir "$FIX" >"$TMP/init.out" 2>"$TMP/init.err" || rc=$?
check init-exit "$rc" "0"
assert_present init-wrote-toml "sabo.toml" "$TMP/init.out"
assert_present init-child "svc" "$TMP/init.out"
if [ -f "$FIX/sabo.toml" ] && [ -f "$FIX/.sabo/state.db" ]; then pass=$((pass+1)); printf 'ok   %s\n' "init-files"; else fail=$((fail+1)); printf 'FAIL %s\n' "init-files"; fi
assert_present init-verify-detect "npm test" "$FIX/sabo.toml"
rc=0
bash "$SABO" init --dir "$FIX" >"$TMP/init2.out" 2>"$TMP/init2.err" || rc=$?
check init-reinit-refused "$rc" "1"
assert_present init-refuse-msg "refusing to overwrite" "$TMP/init2.err"
rc=0
bash "$SABO" init --dir "$FIX" --force --non-interactive >"$TMP/init3.out" 2>"$TMP/init3.err" || rc=$?
check init-force-exit "$rc" "0"

# leading --config <val> prefix: scanned before dispatch, passed through
# to sabo.py (status runs against the named config from another cwd, no
# .sabo created in cwd); unknown subcommand after the prefix unchanged.
mkdir -p "$TMP/elsewhere"
rc=0
( cd "$TMP/elsewhere" && bash "$SABO" --config "$FIX/sabo.toml" status ) >"$TMP/cfg.out" 2>"$TMP/cfg.err" || rc=$?
check config-prefix-status-exit "$rc" "0"
if [ ! -e "$TMP/elsewhere/.sabo" ]; then pass=$((pass+1)); printf 'ok   %s\n' "config-prefix-no-cwd-db"; else fail=$((fail+1)); printf 'FAIL %s\n' "config-prefix-no-cwd-db"; fi
rc=0
bash "$SABO" --config "$FIX/sabo.toml" frobnicate >"$TMP/cfgunk.out" 2>"$TMP/cfgunk.err" || rc=$?
check config-prefix-unknown-exit "$rc" "2"
assert_present config-prefix-unknown-names "unknown subcommand: frobnicate" "$TMP/cfgunk.err"
rc=0
bash "$SABO" --config >"$TMP/cfgnoval.out" 2>"$TMP/cfgnoval.err" || rc=$?
check config-prefix-missing-value-exit "$rc" "2"

# symlink: ROOT resolution through a ~/bin-style symlink in a tmp bin dir.
mkdir -p "$TMP/bin"
ln -s "$SABO" "$TMP/bin/sabo"
rc=0
OUT="$("$TMP/bin/sabo" version 2>"$TMP/symlink.err")" || rc=$?
check symlink-version-exit "$rc" "0"
check symlink-version-output "$OUT" "$EXPECTED_VERSION"

echo "---"
echo "passed: $pass, failed expectations: $fail"
[ "$fail" -eq 0 ]
