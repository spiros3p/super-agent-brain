#!/usr/bin/env bash
# Offline tests for scripts/init.sh + bootstrap.sh upgrade: local tmp
# fixtures only, no network (fake remotes never contacted; bootstrap uses
# a local file:// bare remote).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT="$HERE/init.sh"
BOOTSTRAP="$HERE/bootstrap.sh"

TMP="$(mktemp -d /tmp/init-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
has_line() { if grep -qxF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing line: $3)"; fi; }
count_line() { grep -cxF -- "$2" "$1" 2>/dev/null || true; }

rc=0
# Isolation (audit-fixes S1 fix): default runs use a stub gitleaks on
# PATH (install block skipped, no download ever) and HOME at a tmp dir.
mkdir -p "$TMP/fakebin" "$TMP/home"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/fakebin/gitleaks"; chmod +x "$TMP/fakebin/gitleaks"
run_init() { # <args...>: sets rc, writes $TMP/out $TMP/err, stdin </dev/null
  rc=0
  HOME="$TMP/home" PATH="$TMP/fakebin:$PATH" bash "$INIT" "$@" >"$TMP/out" 2>"$TMP/err" </dev/null || rc=$?
}
# No-gitleaks curated PATH (coreutils symlinks only + failing curl stub):
# simulates a host without gitleaks under full test isolation.
NOGL="$TMP/nogl-bin"; mkdir -p "$NOGL" "$TMP/home-nogl"
for _tool in bash git sed awk grep mktemp dirname basename cat rm cp mv chmod mkdir touch tr head tail cmp sha256sum tar install uname env find sort wc date; do
  _src="$(command -v "$_tool" 2>/dev/null || true)"
  [ -n "$_src" ] && ln -sf "$_src" "$NOGL/$_tool"
done
printf '#!/usr/bin/env bash\nexit 22\n' >"$NOGL/curl"; chmod +x "$NOGL/curl"
_NOGL_BASH="$(command -v bash)"
run_init_nogl() { # <args...>: sets rc, writes $TMP/out $TMP/err
  rc=0
  HOME="$TMP/home-nogl" PATH="$NOGL" "$_NOGL_BASH" "$INIT" "$@" >"$TMP/out" 2>"$TMP/err" </dev/null || rc=$?
}

# Fixture workspace: two git-init'd children (one node w/ fake origin, one
# python w/o remote), a plain dir, and a hidden repo (both excluded).
FIX="$TMP/ws"
mkdir -p "$FIX/web-app" "$FIX/api-service" "$FIX/plain" "$FIX/.hidden-repo"
git init -q "$FIX/web-app"
git -C "$FIX/web-app" remote add origin https://example.invalid/web-app.git
printf '{}\n' >"$FIX/web-app/package.json"
git init -q "$FIX/api-service"
printf '[project]\nname="api"\n' >"$FIX/api-service/pyproject.toml"
git init -q "$FIX/.hidden-repo"
printf '# keep me\npreexisting-no-newline' >"$FIX/.gitignore"

snapshot() { # <dir>: sorted file paths + hashes (excluding .git internals)
  (cd "$1" && find . -type f -not -path './*/.git/*' -not -path './.git/*' | LC_ALL=C sort | xargs sha256sum 2>/dev/null)
}

# 1. --dry-run writes nothing (no scripts/, no .bak, no .gitignore change),
#    but prints the detection plan + would-write conf.
BEFORE="$(snapshot "$FIX")"
run_init --dir "$FIX" --dry-run
eq "dryrun-exit" "$rc" "0"
has "dryrun-plan-web" "$TMP/out" "web-app"
has "dryrun-plan-remote" "$TMP/out" "https://example.invalid/web-app.git"
has "dryrun-plan-missing" "$TMP/out" "MISSING"
has "dryrun-plan-node" "$TMP/out" "node"
has "dryrun-plan-python" "$TMP/out" "python"
has "dryrun-shows-conf" "$TMP/out" "web-app|https://example.invalid/web-app.git"
has "dryrun-shows-fill" "$TMP/out" "api-service|FILL"
eq "dryrun-fs-untouched" "$(snapshot "$FIX")" "$BEFORE"
has "dryrun-scope-intent" "$TMP/out" "would scaffold"
has "dryrun-scope-intent-file" "$TMP/out" ".opencode-scope.json"
has "dryrun-scope-commit-instruction" "$TMP/out" "commit it to the base branch"
if [ ! -e "$FIX/web-app/.opencode-scope.json" ]; then ok "dryrun-no-scope-file"; else bad "dryrun-no-scope-file"; fi
if [ ! -e "$FIX/scripts" ]; then ok "dryrun-no-scripts-dir"; else bad "dryrun-no-scripts-dir"; fi
if [ ! -e "$FIX/scripts/workspace.conf.bak" ]; then ok "dryrun-no-bak"; else bad "dryrun-no-bak"; fi

# 2. Real run (stdin </dev/null works): conf slug in commented form
#    (# WORKSPACE_SLUG=..., the only form conf-lib.sh parses), dir|remote
#    lines, FILL for missing remote; plain/hidden children excluded.
run_init --dir "$FIX"
eq "run-exit" "$rc" "0"
CONF="$FIX/scripts/workspace.conf"
has_line "conf-slug-commented" "$CONF" "# WORKSPACE_SLUG=ws"
# Pin template comments (productize review fix5a): mirrors workspace.conf.
has_line "conf-pin-template-dsh" "$CONF" "# HARNESS_DSH_PIN="
has_line "conf-pin-template-opencode" "$CONF" "# HARNESS_OPENCODE_PIN="
has_line "conf-owner-confirm-template" "$CONF" "# OWNER_CONFIRM_USER="
has "conf-pin-template-note" "$CONF" "# Harness version pins checked by scripts/doctor.sh: set a pin to the"
# Contract tests: doctor's workspace-conf cross-check cannot run here
# (doctor.sh lands via epic S3), so conf_value is the contract proxy:
# (a) conf-lib.sh parses the generated slug exactly; (b) every
# non-comment, non-blank line matches '<dir>|<remote|FILL>' shape
# (bootstrap-consumable; the commented slug line must not leak in).
# shellcheck disable=SC1091
. "$HERE/conf-lib.sh"
eq "confvalue-slug" "$(conf_value "$CONF" WORKSPACE_SLUG)" "ws"
bad_lines=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in ''|'#'*) continue ;; esac
  if [[ "$line" =~ ^[^|[:space:]]+\|[^|[:space:]][^|]*$ ]]; then :; else bad_lines=$((bad_lines+1)); echo "  bad conf line: $line"; fi
done <"$CONF"
eq "conf-bootstrap-shape" "$bad_lines" "0"
has_line "conf-web-line" "$CONF" "web-app|https://example.invalid/web-app.git"
has_line "conf-api-fill" "$CONF" "api-service|FILL"
if grep -qF 'plain|' "$CONF"; then bad "conf-excludes-plain"; else ok "conf-excludes-plain"; fi
if grep -qF 'hidden-repo' "$CONF"; then bad "conf-excludes-hidden"; else ok "conf-excludes-hidden"; fi
has "conf-header-example" "$CONF" "# web-app|git@github.com:your-org/web-app.git"
if [ ! -e "$CONF.bak" ]; then ok "first-run-no-bak"; else bad "first-run-no-bak"; fi

# .gitignore: pre-existing content preserved, entries appended once on
# their own lines (despite no trailing newline in the seed).
has "gitignore-preserved" "$FIX/.gitignore" "preexisting-no-newline"
eq "gitignore-web-once" "$(count_line "$FIX/.gitignore" "web-app")" "1"
eq "gitignore-api-once" "$(count_line "$FIX/.gitignore" "api-service")" "1"

# S3 scope scaffold: both child repos lacking .opencode-scope.json get
# the template copy + commit-to-base instruction printed.
if cmp -s "$FIX/web-app/.opencode-scope.json" "$HERE/../templates/opencode-scope.json"; then ok "scope-scaffold-web"; else bad "scope-scaffold-web"; fi
if cmp -s "$FIX/api-service/.opencode-scope.json" "$HERE/../templates/opencode-scope.json"; then ok "scope-scaffold-api"; else bad "scope-scaffold-api"; fi
has "scope-scaffold-printed" "$TMP/out" "scaffolded"
has "scope-commit-instruction" "$TMP/out" "commit it to the base branch"
has "scope-base-ref-note" "$TMP/out" "role-scope reads the base ref via API"

# S3 ruleset template: protects main AND dev; required-check context is
# an adjust-per-repo placeholder (print-only payload shape verified).
has "ruleset-main-ref" "$TMP/out" '"refs/heads/main"'
has "ruleset-dev-ref" "$TMP/out" '"refs/heads/dev"'
has "ruleset-placeholder-note" "$TMP/out" "adjust-per-repo"

# 3. Pre-existing conf is preserved as .bak (cp -p content) before rewrite.
# S3: an existing .opencode-scope.json is never overwritten by scaffold.
printf 'custom-scope\n' >"$FIX/web-app/.opencode-scope.json"
printf 'OLDCONF=1\n' >"$CONF"
run_init --dir "$FIX"
eq "rerun-exit" "$rc" "0"
if cmp -s "$FIX/web-app/.opencode-scope.json" <(printf 'custom-scope\n'); then ok "scope-never-overwrite"; else bad "scope-never-overwrite"; fi
has "scope-existing-note" "$TMP/out" "leaving untouched"
if cmp -s "$CONF.bak" <(printf 'OLDCONF=1\n'); then ok "bak-content-old"; else bad "bak-content-old"; fi
has "clobber-warning" "$TMP/err" "WARNING: overwriting existing workspace.conf"
has_line "conf-regenerated" "$CONF" "api-service|FILL"

# 4. Idempotent: third run byte-identical conf/.gitignore, no dup lines,
#    and .bak not refreshed (mtime/content churn-free).
CONF_HASH="$(sha256sum "$CONF" | cut -d' ' -f1)"
GI_HASH="$(sha256sum "$FIX/.gitignore" | cut -d' ' -f1)"
BAK_MTIME="$(stat -c %Y "$CONF.bak")"
sleep 1
run_init --dir "$FIX"
eq "idem-exit" "$rc" "0"
eq "idem-conf-identical" "$(sha256sum "$CONF" | cut -d' ' -f1)" "$CONF_HASH"
eq "idem-gitignore-identical" "$(sha256sum "$FIX/.gitignore" | cut -d' ' -f1)" "$GI_HASH"
eq "idem-bak-not-refreshed" "$(stat -c %Y "$CONF.bak")" "$BAK_MTIME"
eq "idem-gitignore-web-once" "$(count_line "$FIX/.gitignore" "web-app")" "1"
eq "idem-gitignore-api-once" "$(count_line "$FIX/.gitignore" "api-service")" "1"

# 4b. Non-interactive flag (productize review fix1): documented no-op.
#     Direct init.sh --non-interactive (even before --dir) exits 0 and
#     prints the plan; usage line lists the flag.
run_init --non-interactive --dir "$FIX" --dry-run
eq "noninteractive-exit" "$rc" "0"
has "noninteractive-plan" "$TMP/out" "web-app"
has "noninteractive-dryrun" "$TMP/out" "Dry run"
run_init --bogus
has "usage-lists-noninteractive" "$TMP/err" "--non-interactive"

# 4c. Preserved keys (productize review fix5b): uncommented KEY=VALUE lines
#     (pins, ALLOWED_PROVIDERS, custom) survive a rewrite verbatim in a
#     preserved block; uncommented WORKSPACE_SLUG and stale service lines
#     do NOT (slug regenerated commented, services re-detected); second
#     run byte-identical (idempotent with the preserved block).
cat >"$CONF" <<'EOF'
# WORKSPACE_SLUG=ws
HARNESS_DSH_PIN=dsh-1.2.3
HARNESS_OPENCODE_PIN=oc-4.5
ALLOWED_PROVIDERS=acme
CUSTOM_KEY=keep-me
WORKSPACE_SLUG=stale-uncommented
web-app|https://example.invalid/stale.git
EOF
run_init --dir "$FIX"
eq "preserve-exit" "$rc" "0"
has_line "preserve-block-header" "$CONF" "# preserved from previous config"
has_line "preserve-dsh-pin" "$CONF" "HARNESS_DSH_PIN=dsh-1.2.3"
has_line "preserve-opencode-pin" "$CONF" "HARNESS_OPENCODE_PIN=oc-4.5"
has_line "preserve-allowed-providers" "$CONF" "ALLOWED_PROVIDERS=acme"
has_line "preserve-custom-key" "$CONF" "CUSTOM_KEY=keep-me"
has_line "preserve-slug-commented" "$CONF" "# WORKSPACE_SLUG=ws"
eq "preserve-no-uncommented-slug" "$(grep -cxF 'WORKSPACE_SLUG=stale-uncommented' "$CONF" || true)" "0"
if grep -qF 'stale.git' "$CONF"; then bad "preserve-stale-service-dropped"; else ok "preserve-stale-service-dropped"; fi
has_line "preserve-service-regenerated" "$CONF" "web-app|https://example.invalid/web-app.git"
CONF_HASH2="$(sha256sum "$CONF" | cut -d' ' -f1)"
run_init --dir "$FIX"
eq "preserve-idem-exit" "$rc" "0"
eq "preserve-idem-identical" "$(sha256sum "$CONF" | cut -d' ' -f1)" "$CONF_HASH2"

# 4d. Preserved commented-form keys (productize review fix5 residual):
#     "# KEY=value" lines with a non-empty value survive a rewrite (the
#     only form conf-lib.sh conf_value reads); WORKSPACE_SLUG stays the
#     regenerated commented line; uncommented CUSTOM wins over a commented
#     CUSTOM dup; empty-value commented template lines are not duplicated;
#     second run byte-identical.
cat >"$CONF" <<'EOF'
# WORKSPACE_SLUG=ws
# HARNESS_DSH_PIN=1.2.3
# ALLOWED_PROVIDERS=acme
# HARNESS_OPENCODE_PIN=
  # EXTRA_KEY=spaced
CUSTOM=1
# CUSTOM=comment-dup
EOF
run_init --dir "$FIX"
eq "preserve-commented-exit" "$rc" "0"
eq "preserve-commented-dsh-confvalue" "$(conf_value "$CONF" HARNESS_DSH_PIN)" "1.2.3"
eq "preserve-commented-allowed-confvalue" "$(conf_value "$CONF" ALLOWED_PROVIDERS)" "acme"
eq "preserve-commented-extra-confvalue" "$(conf_value "$CONF" EXTRA_KEY)" "spaced"
eq "preserve-commented-slug-confvalue" "$(conf_value "$CONF" WORKSPACE_SLUG)" "ws"
has_line "preserve-commented-dsh-line" "$CONF" "# HARNESS_DSH_PIN=1.2.3"
has_line "preserve-commented-allowed-line" "$CONF" "# ALLOWED_PROVIDERS=acme"
has_line "preserve-commented-custom-uncommented" "$CONF" "CUSTOM=1"
eq "preserve-commented-slug-once" "$(count_line "$CONF" "# WORKSPACE_SLUG=ws")" "1"
eq "preserve-commented-dsh-once" "$(count_line "$CONF" "# HARNESS_DSH_PIN=1.2.3")" "1"
eq "preserve-commented-empty-template-once" "$(count_line "$CONF" "# HARNESS_OPENCODE_PIN=")" "1"
eq "preserve-commented-custom-dup-skipped" "$(count_line "$CONF" "# CUSTOM=comment-dup")" "0"
CONF_HASH3="$(sha256sum "$CONF" | cut -d' ' -f1)"
run_init --dir "$FIX"
eq "preserve-commented-idem-exit" "$rc" "0"
eq "preserve-commented-idem-identical" "$(sha256sum "$CONF" | cut -d' ' -f1)" "$CONF_HASH3"

# 5. Usage -> 2, detection failure (missing dir) -> 1.
run_init --bogus
eq "usage-unknown-exit" "$rc" "2"
run_init --dir
eq "usage-nodirval-exit" "$rc" "2"
run_init --dir "$TMP/does-not-exist"
eq "missing-dir-exit" "$rc" "1"

# 6. Bootstrap upgrade in a copied minimal tree: local file:// bare remote
#    clones; doctor absent degrades gracefully; init dry-run plan + next
#    lines printed; exit 0.
SRC="$TMP/src"; BARE="$TMP/bare.git"; MINI="$TMP/mini"
git init -q "$SRC"
printf 'hello\n' >"$SRC/marker.txt"
git -C "$SRC" -c user.email=t@t -c user.name=t add marker.txt
git -C "$SRC" -c user.email=t@t -c user.name=t commit -q -m init
git clone -q --bare "$SRC" "$BARE"
mkdir -p "$MINI/scripts"
cp "$BOOTSTRAP" "$INIT" "$MINI/scripts/"
printf 'svc|file://%s\n' "$BARE" >"$MINI/scripts/workspace.conf"

rc=0
bash "$MINI/scripts/bootstrap.sh" >"$TMP/boot.out" 2>"$TMP/boot.err" </dev/null || rc=$?
eq "bootstrap-exit" "$rc" "0"
if [ -f "$MINI/svc/marker.txt" ]; then ok "bootstrap-cloned"; else bad "bootstrap-cloned"; fi
has "bootstrap-doctor-absent-note" "$TMP/boot.out" "doctor.sh not present"
has "bootstrap-init-plan" "$TMP/boot.out" "init.sh plan"
has "bootstrap-next-steps" "$TMP/boot.out" "Next steps:"
has "bootstrap-next-setup" "$TMP/boot.out" "SETUP.md"
has "bootstrap-next-demo" "$TMP/boot.out" "Demo:"

# 7. Doctor present but failing: warn-only, bootstrap still exits 0.
printf '#!/bin/sh\necho doctor-ran\n exit 3\n' >"$MINI/scripts/doctor.sh"
chmod +x "$MINI/scripts/doctor.sh"
rc=0
bash "$MINI/scripts/bootstrap.sh" >"$TMP/boot2.out" 2>"$TMP/boot2.err" </dev/null || rc=$?
eq "bootstrap-doctor-fail-exit" "$rc" "0"
has "bootstrap-doctor-ran" "$TMP/boot2.out" "doctor-ran"
has "bootstrap-doctor-warn" "$TMP/boot2.out" "WARN: doctor.sh failed"

# 8. Pre-push gate activation (owner directive 2026-12-29): a git-repo
# workspace shipping .githooks/pre-push gets core.hooksPath set by a real
# init; --dry-run prints intent only and sets nothing.
WS2="$TMP/ws-hooks"
mkdir -p "$WS2/.githooks" "$WS2/svc"
cp "$HERE/../.githooks/pre-push" "$WS2/.githooks/pre-push"
git init -q "$WS2"
git init -q "$WS2/svc"
run_init --dir "$WS2" --dry-run
eq "hooks-dryrun-exit" "$rc" "0"
has "hooks-dryrun-intent" "$TMP/out" "would activate pre-push gate"
eq "hooks-dryrun-unset" "$(git -C "$WS2" config --get core.hooksPath 2>/dev/null || true)" ""
run_init --dir "$WS2"
eq "hooks-init-exit" "$rc" "0"
has "hooks-activated-printed" "$TMP/out" "activated pre-push gate"
eq "hooks-path-set" "$(git -C "$WS2" config --get core.hooksPath 2>/dev/null || true)" "$WS2/.githooks"

# Gitleaks install isolation (audit-fixes S1 fix): dry-run prints the
# install intent even with gitleaks absent; real init with offline
# (failing) curl warns with the manual command, exits 0, writes nothing.
run_init_nogl --dir "$FIX" --dry-run
eq "gitleaks-dryrun-exit" "$rc" "0"
has "gitleaks-dryrun-intent" "$TMP/out" "would install gitleaks v8.30.1"
run_init_nogl --dir "$FIX"
eq "gitleaks-real-offline-exit" "$rc" "0"
if grep -qF "manual install" "$TMP/err"; then ok "gitleaks-offline-warn-manual"; else bad "gitleaks-offline-warn-manual"; cat "$TMP/err"; fi
if [ ! -e "$TMP/home-nogl/.local/bin/gitleaks" ]; then ok "gitleaks-offline-home-clean"; else bad "gitleaks-offline-home-clean"; fi

# Approver local conf (audit-fixes S2/U1): flag writes gitignored local
# file 0600 and tracked line stays empty; tracked value migrates.
WSF="$TMP/ws-flag"; mkdir -p "$WSF"
run_init --dir "$WSF" --owner-confirm-user alice
eq "approver-flag-exit" "$rc" "0"
if [ -f "$WSF/scripts/workspace.local.conf" ] && grep -qxF '# OWNER_CONFIRM_USER=alice' "$WSF/scripts/workspace.local.conf"; then ok "approver-flag-local-written"; else bad "approver-flag-local-written"; fi
_eq_mode="$(stat -c '%a' "$WSF/scripts/workspace.local.conf" 2>/dev/null || true)"
eq "approver-flag-local-mode600" "$_eq_mode" "600"
if grep -qxF '# OWNER_CONFIRM_USER=' "$WSF/scripts/workspace.conf"; then ok "approver-flag-tracked-empty"; else bad "approver-flag-tracked-empty"; fi
WSM="$TMP/ws-mig"; mkdir -p "$WSM/scripts"
printf '# WORKSPACE_SLUG=migws\n# OWNER_CONFIRM_USER=bob\n' >"$WSM/scripts/workspace.conf"
run_init --dir "$WSM"
eq "approver-migrate-exit" "$rc" "0"
if [ -f "$WSM/scripts/workspace.local.conf" ] && grep -qxF '# OWNER_CONFIRM_USER=bob' "$WSM/scripts/workspace.local.conf"; then ok "approver-migrated-to-local"; else bad "approver-migrated-to-local"; fi
if grep -qxF '# OWNER_CONFIRM_USER=' "$WSM/scripts/workspace.conf" && ! grep -qF 'OWNER_CONFIRM_USER=bob' "$WSM/scripts/workspace.conf"; then ok "approver-migrate-tracked-cleared"; else bad "approver-migrate-tracked-cleared"; fi
has "approver-migrate-notice" "$TMP/out" "moved tracked approver"
# Regression (S2 fix): uncommented approver line migrates too.
WSU="$TMP/ws-uncommented"; mkdir -p "$WSU/scripts"
printf '# WORKSPACE_SLUG=uws\nOWNER_CONFIRM_USER=dave\n' >"$WSU/scripts/workspace.conf"
run_init --dir "$WSU"
eq "approver-uncommented-exit" "$rc" "0"
if [ -f "$WSU/scripts/workspace.local.conf" ] && grep -qxF '# OWNER_CONFIRM_USER=dave' "$WSU/scripts/workspace.local.conf"; then ok "approver-uncommented-migrated"; else bad "approver-uncommented-migrated"; fi
has "approver-uncommented-notice" "$TMP/out" "moved tracked approver"
if grep -qF 'OWNER_CONFIRM_USER=dave' "$WSU/scripts/workspace.conf"; then bad "approver-uncommented-tracked-cleared"; else ok "approver-uncommented-tracked-cleared"; fi
# Regression (S2 fix): shadowed-commented edge must not lose the
# diverted approver (pre-fix: shadow-dedup else-branch cleared it).
WSS="$TMP/ws-shadow"; mkdir -p "$WSS/scripts"
printf '# WORKSPACE_SLUG=sws\n# OWNER_CONFIRM_USER=dave\nFOO=bar\n# FOO=baz\n' >"$WSS/scripts/workspace.conf"
run_init --dir "$WSS"
eq "approver-shadow-exit" "$rc" "0"
if [ -f "$WSS/scripts/workspace.local.conf" ] && grep -qxF '# OWNER_CONFIRM_USER=dave' "$WSS/scripts/workspace.local.conf"; then ok "approver-shadow-migrated"; else bad "approver-shadow-migrated"; cat "$TMP/out"; fi
has "approver-shadow-notice" "$TMP/out" "moved tracked approver"
if grep -qF 'OWNER_CONFIRM_USER=dave' "$WSS/scripts/workspace.conf"; then bad "approver-shadow-tracked-cleared"; else ok "approver-shadow-tracked-cleared"; fi
if grep -qxF 'FOO=bar' "$WSS/scripts/workspace.conf"; then ok "approver-shadow-foo-preserved"; else bad "approver-shadow-foo-preserved"; fi
WSD="$TMP/ws-dry"; mkdir -p "$WSD/scripts"
printf '# WORKSPACE_SLUG=dryws\n# OWNER_CONFIRM_USER=carol\n' >"$WSD/scripts/workspace.conf"
run_init --dir "$WSD" --dry-run
eq "approver-dryrun-exit" "$rc" "0"
has "approver-dryrun-intent" "$TMP/out" "would migrate tracked OWNER_CONFIRM_USER"
if [ ! -e "$WSD/scripts/workspace.local.conf" ]; then ok "approver-dryrun-writes-nothing"; else bad "approver-dryrun-writes-nothing"; fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
