# scripts/ - Deterministic helpers

> Kept bash helpers + the Python runner (`sabo.py`, sole executor since wave-3). Deleted bash queue/wrapper/merge stack is gone; history in CHANGELOG/ADRs.

| Script | Purpose |
|---|---|
| `bootstrap.sh` | Clone/fetch all repos listed in `scripts/workspace.conf` (plain git clones, never submodules); then warn-only `doctor.sh` if present, informational `sabo init --dry-run` plan, next-step pointers |
| `bootstrap.test.sh` | Offline tests for `bootstrap.sh` (temp `workspace.conf` + local bare remotes: clone/fetch loop paths incl. nested dirs, FILL/blank-remote skips, warn-only doctor/sabo dry-run stubs, missing conf) |
| `dsh-orchestrator.sh` | Load provider keys from `~/.local/share/opencode/auth.json`, `cd` workspace root, launch `dsh` with `dsh/models/orchestrator.yml` (or `--fallback`) |
| `dsh-orchestrator.test.sh` | Offline tests for `dsh-orchestrator.sh` (stub `dsh` via PATH/`DSH_BIN` + fixture auth.json: primary vs `--fallback` patch/profile/provider-key selection, env preset wins, missing key/auth/`dsh` exit 4, XDG auth default) |
| `conf-lib.sh` | Shared `workspace.conf` readers + routing.json getters sourced by kept bash (`check-model-routing.sh`, doctor, executor-preflight): `conf_value` (first-`=` split, commented-form keys), `conf_value_local` (gitignored `workspace.local.conf` first), `workspace_slug`/`custom_providers`, cached `dr_routing_*` getters (routing.json single home, fail-closed) + `dr_model_family`/`dr_needs_reason` |
| `executor-preflight.sh` | Executor host preflight (gh auth, node/npm, git checkout, node_modules) + per-repo `VERIFY_CMD_<SLUG>` check from brain `scripts/workspace.conf` (`bash -c` in repo top; unset = skipped pass line, today behavior) |
| `check-model-routing.sh` | Validate `dsh/models/*.yml`/`opencode/models/*.json` + `routing.json` (fail-closed when missing/malformed; orchestrator must match `dsh/models/orchestrator.yml`); enforce cross-family reviewer diversity, `ROUTING.md` table/lane parity, generated-table drift (committed section == `generate-routing-table.sh` output, first-differing-row named), `thinking` variant for opencode lane models matching the `routing.json` `thinking_variant_models` patterns |
| `../routing.json` | Single routing home (repo root): orchestrator/minimal/flagship/allowed/thinking/smoke; read via conf-lib.sh cached getters (no fallback defaults; missing/malformed fails closed in `check-model-routing.sh`); slug change = edit routing.json + `dsh/models/orchestrator.yml`, regenerate table |
| `generate-routing-table.sh` | Print the `ROUTING.md` routing table (header + rows) generated from `opencode/models/*.json` lane files + `routing.json` orchestrator row (+ `dsh/models/orchestrator-fallback.yml` fallback rung); `--write` replaces between `<!-- BEGIN GENERATED ROUTING TABLE -->`/`<!-- END GENERATED ROUTING TABLE -->` markers in `ROUTING.md`; no args = stdout; exit 2 on missing/malformed inputs or absent/duplicated markers |
| `generate-skill-index.sh` | Regenerate local-skill rows of `.agents/SKILL_DIRECTORY.md` (Description = frontmatter description first sentence, single line) and `.agents/SKILL_SOURCES.md` §Trigger registry (Signal = documented `Use`/`Invoke when|for|at|on` extraction from the same description; Trigger type curated/preserved, `task` for inserted rows) from every `.agents/skills/*/SKILL.md` frontmatter; missing rows inserted (incl. misplaced-row move), remote/curated rows untouched byte-for-byte, idempotent; default/`--write` rewrites in place, `--check` prints `drift: <skill>: ...` per drifting local row and exits 1 (2 on missing/malformed inputs); `--root DIR` overrides repo root |
| `check-brief-secrets.sh` | Scan briefs for accidental API keys/tokens/secret literals pre-dispatch (S3: bearer pattern requires a long mixed-charset token so auth prose passes; `db_dsn_password` catches scheme://user:password@host DSNs; audit-fixes S1: assignment family (password/api-key/secret/token names) fires only on literal-secret value shapes — quoted ≥10 or unquoted ≥8 mixed letter+digit, dotted/bracket/`$`-ref values excluded; Authorization fires only on long token values; new prefix patterns nvidia/huggingface/github-app-user/telegram/slack-webhook/azure-accountkey/jwt/aws-secret; `--exceptions` TSV with scope globs, token-prefix/private-key/bearer/DSN patterns never exceptable, malformed TSV exit 2; v1 step 5 F26: `*KEY=`/bare `KEY=` assignment names fire on ≥12-char token-charset literal values quoted or unquoted (`MONKEY=` excluded), `key_assignment` exceptionable like siblings) |
| `quota-meter.sh` | Query rolling 5h/weekly/monthly usage windows (warn 80%, critical 95%); `--snapshot FILE` atomically writes TSV cache; curl bounded by `--connect-timeout 5 --max-time 20`. Standalone operator tool since wave-3 (runner does not call it) |
| `secret-registry.sh` | Per-ticket secret registry (`<state>/secrets.tsv`, 0600, flock) + longest-first `[REDACTED]` redaction; encrypted at rest when `.enc` present (openssl, operator keyfile); `encrypt`/`rekey` migration. Kept bash (doctor checks registry mode) |
| `ticket.sh` / `ticket.py` | Create/send/reply/close/list tickets in `TICKETS.json`; `retry` resend failures counted by class (`sends failed=N (transport=T data=D)` summary), exit 1 iff any failed (audit-p0 B4) |
| `tickets-remind.sh` / `tickets_remind.py` | Send one 24h reminder open tickets, mark 72h `stale`; failed unsent/resend + reminder sends counted by class (same summary line), exit 1 iff any failed (audit-p0 B4) |
| `../pyproject.toml` | Root tool-only Python config: ruff (`line-length=120`, lint `select=["E","F"]`, baseline-minimal) + pytest `testpaths=["scripts/tests"]`; no `[build-system]`/`[project]` (scripts are loose modules) |
| `tests/test_ticket_lib.py` | Offline pytest suite: `load_env` parity vs shared `env-fixtures/` (substitution/backtick/bad-key rejection, duplicate last-wins, quote strip), reminder pure helpers (`parse_opened`/`envelope_for`), send-failure classification/counting + nonzero exits (stubbed send, no network); `tests/conftest.py` puts `scripts/` on `sys.path` |
| `autoclose-info-tickets.py` | Auto-close stale `INFO` tickets older 72h (dry-run default; `--apply` closes) |
| `doctor.sh` | Operator readiness check (binaries, git identity, `workspace.conf`, lane files, exec bits of kept scripts, skill-index drift (`generate-skill-index.sh --check`, FAIL naming the drifting skill; missing local rows count as drift), harness pins, placeholders, secret-registry mode, optional `--network` via executor-preflight; ruleset check WARN-informational since wave-3); exit 0/1/2 |
| `doctor.test.sh` | Offline tests for `doctor.sh` (PATH-shim binaries, fixture conf/pins, `--json` parse, missing binary/conf failures, skill-index drift corrupt/restore + generator idempotence in a temp fixture) |
| `sabo` | Front door: `init/add/run/status/log/retry/worker` exec `scripts/sabo.py`, `doctor` execs `scripts/doctor.sh`, `version` prints `VERSION`, `help` usage; clone-local or symlink onto PATH; symlink-safe via `readlink -f` |
| `sabo.test.sh` | Offline tests for `sabo` (version/help/exit codes, doctor passthrough, `init` writes sabo.toml+DB and refuses re-init without `--force`, symlink `version`) |
| `sabo.py` | Python+SQLite runner (v1 steps 9a/9b, the only executor since wave-3): `init` (scaffold sabo.toml+DB, detect child repos + verify cmds, refuse overwrite w/o `--force`)/`add`/`run`/`status`/`log`/`retry`/`worker` from one `sabo.toml` + one SQLite `state_db` (CAS, start journal, dead-pid recovery to `interrupted`); spawn `opencode run --standalone --auto --session` (plan/review deny cfg, review ephemeral); per-repo lock = only limit (canonical git-common-dir key, F16), SIGTERM graceful stop; attach local->origin->base (divergence stops pre-spawn, diffs from attach merge-base); verify gate (repair x2, no cmd = `unverified` never `done`); C4 review-repair (last-line verdict, plan-lane tree-digest integrity guard: mutated tree = `unverified`, x2 rounds); E4 provider fallback once; guarded scan/commit/push/PR (secret/junk name refusal, brief-secrets per-file + required gitleaks, remote SHA == local; `pushed_no_pr` != done, local-only = `done`+`local_only=1`); finalize cleanup every path (stash/patch/quarantine -> restore base clean); session GC 7d; no env seams (F23) |
| `../tests/blackbox/test_runner_parity.py` | Black-box parity suite for `sabo.py` (stub binaries via sabo.toml keys, throwaway repos + bare remotes, 31 cases): happy done + spawn flags, verify repair/limit, unverified + next-task unblocked, review-repair/exhausted/head-moved/tree-mutation/last-line verdict, merge-base diff, provider fallback, local-only, re-clone resume, CAS/kill-resume, symlink lock, parallel repos, divergence stop, `pushed_no_pr`, lane env, timeout/SIGTERM kills, notify webhook, session GC, scanner carve-outs, `sabo init` parity (toml rows + DB + refuse-overwrite). Run in `run-tests.sh` (`pytest -q tests/blackbox`) |
| `run-tests.sh` | Run full offline suite (zero keys/network) by glob discovery + Python parity when present (`ruff check scripts`; pytest via `pytest` binary or `python3 -m pytest` — scripts/tests and tests/blackbox each run or SKIP on separate lines, summary counts passed/skipped/failed distinctly, exit nonzero only on failures); CI `.github/workflows/offline-suite.yml` on PRs to `main` |
| `check-adr-refs.test.sh` | Offline test: refs to the never-issued ADR number fail anywhere but its DECISIONS/README.md tombstone row, ADR-009 file/index row verified, deleted-script citations in enforcement context fail in live ADRs/ROUTING.md/REVIEW.md (superseded ADRs + CHANGELOG exempt) |

## Offline suites

Suite list mirrors `run-tests.sh` glob discovery; update rows when adding/removing suites.


<!-- BEGIN SUITES -->
| Suite | Purpose |
|---|---|
| `scripts/check-model-routing.sh` | Validate model routing files for both seats. |
| `scripts/autoclose-info-tickets.test.sh` | Offline tests for autoclose-info-tickets.py. |
| `scripts/bootstrap.test.sh` | Offline tests for bootstrap.sh (local bare remotes: clone/fetch loop paths, FILL/blank skips, warn-only doctor/sabo stubs). |
| `scripts/check-adr-refs.test.sh` | Offline test: never-issued ADR tombstone-only, linked ADR-009 row, deleted-script enforcement ban in live ADRs/ROUTING/REVIEW. |
| `scripts/check-brief-secrets.test.sh` | Tests for check-brief-secrets.sh. |
| `scripts/check-model-routing.test.sh` | Offline tests for check-model-routing.sh. |
| `scripts/doctor.test.sh` | Offline tests for doctor.sh (PATH-shim fake binaries). |
| `scripts/dsh-orchestrator.test.sh` | Offline tests for dsh-orchestrator.sh (stub dsh binary + auth env selection incl. --fallback). |
| `scripts/executor-preflight.test.sh` | Tests for executor-preflight.sh. |
| `scripts/quota-meter.test.sh` | Offline tests for quota-meter.sh (stub curl only). |
| `scripts/sabo.test.sh` | Offline tests for sabo shim + sabo.py init. |
| `scripts/secret-registry.test.sh` | Offline tests for secret-registry.sh. |
| `scripts/ticket-lib.test.sh` | Offline tests for ticket_lib.py env-as-data parser + notify token. |
| `scripts/tickets-remind.test.sh` | Offline tests for tickets_remind.py. |
<!-- END SUITES -->

## Running the offline test suite

Run `bash scripts/run-tests.sh` (discovery + suite table: §Offline suites above). Per-suite direct commands: same table + script header.
