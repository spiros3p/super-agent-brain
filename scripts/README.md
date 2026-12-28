# scripts/ - Deterministic helpers

> Scripts produce deterministic FACTS, enforce hard guardrails — LLM seats never burn tokens/bypass policy. `digest.sh` sole read-only exception: launches headless read-only orchestrator digest session.

| Script | Purpose |
|---|---|
| `bootstrap.sh` | Clone/fetch all repos listed in `scripts/workspace.conf` (plain git clones, never submodules); then warn-only `doctor.sh` if present, informational `init.sh --dry-run` plan, next-step pointers |
| `init.sh` | Non-interactive workspace init (`--dir`, `--dry-run`): detect child service repos, write `scripts/workspace.conf` (commented-form `# WORKSPACE_SLUG=<slug>` parsed by `conf-lib.sh`, `dir|remote` / `FILL` lines, `.bak` on change) + append child names to `.gitignore`; idempotent, never prompts |
| `init.test.sh` | Offline tests for `init.sh` + bootstrap upgrade (tmp fixtures, local `file://` bare remote, dry-run/idempotency/`.bak` checks) |
| `dsh-orchestrator.sh` | Load provider keys from `~/.local/share/opencode/auth.json`, `cd` workspace root, launch `dsh` with `dsh/models/orchestrator.yml` (or `--fallback`) |
| `opencode-exec.sh` | Isolate executor state per ticket, verify clean main-dir checkout (fail-closed git status), safe-attach `opencode/<ticket>`, run `opencode run` with lane model; HIGH brief needs a verified `--owner-confirmation` GitHub reference (supplied refs verified at any risk level); append `review-outcomes.tsv` ok row after a successful review-lane run; editing lanes leave changes UNCOMMITTED (footer forbids model stage/commit/push) and the wrapper scripted-commits post-session (`scripted-commit.sh`: stage, credential-scan, commit `<lane>(<ticket>): sabo dispatch`, push; credential-blocked (either 21 shape: staged-block dirty-unstaged / range-block local-commit-unpushed; staged = no stash + `BLOCKED-CREDENTIAL` ledger row, range = local commit kept, no ledger row; exit 1); other dirty finish stashed (`sabo dirty-finish ticket=<t>`), ledgered in `dirty-finishes.tsv`, ACTION-ticketed; per-ticket state dir 0700 (incl. `data/`, idempotent chmod at dispatch) + post-run transcript sweep at rest (`*.txt`/`*.md`/`*.jsonl`/`*.log`, `--all`, temp+mv; sqlite `.db` excluded; sweep failure warns, dispatch rc preserved); pre-exec runtime-facts block (local queue/quota/endpoint/lane/orchestrator-model facts, advisory) injected after the sync preamble + appended to last-run post-run); local slot locks `local-slot-<i>.lock` up to `LOCAL_MAX_EXECUTORS` (`SABO_LOCAL_WORKERS` env wins, default 1 = slot-1 only, invalid exits 64) |
| `dispatch-guard.sh` | Pre-dispatch gate: validate lane, ticket, task-class, dir/repo, reviewer discipline, flagship reason, smoke-then-batch, `--owner-confirmation` reference shape (offline only; executors verify existence), fresh token-scope FAIL (read-only snapshot; stale/WARN warn-only); fail-closed on git status failure |
| `orchestrator-governor.sh` | Classify intended orchestrator action (`read-only|merge|transport` allowed w/ dispatch-log evidence for merge/transport; `task|owner-only` denied, exit 64) |
| `orchestrator-jobs.sh` | Local executor job ledger (`record`, `list`, `clear`; up to `LOCAL_MAX_EXECUTORS` local executors, `SABO_LOCAL_WORKERS` env wins, default 1) |
| `main-dir.sh` | Validate dispatch path registered service main checkout (`scripts/workspace.conf`) or workspace root (`platform`) |
| `repo-queue.sh` | Per-repo dispatch queue (`flock`-guarded TSV + brief/args files, reviews first; `park` verb + `.parked` marker) |
| `queue-pump.sh` | Cron entrypoint draining `repo-queue.tsv` in batches of up to `LOCAL_MAX_EXECUTORS` tickets (default 1 = serial; pump stays singleton, same-repo never parallel), 500MB free-memory floor + optional `LOCAL_WORKER_RAM_EST_MB` per-alive-worker admission (quota/token-scope-refusal park-not-block); post-run critic blocks on git-status failure |
| `queue-lib.sh` | Shared queue helpers sourced by `repo-queue.sh` + `queue-pump.sh` (`queue_slug` payload-path rule, single definition) |
| `conf-lib.sh` | Shared `workspace.conf` readers sourced by executor scripts (`conf_value` first-`=` split so command values keep spaces/`=`/`conf_slug_of` basename-slugify for `VERIFY_CMD_<SLUG>`/`RELEASE_CMD_<SLUG>` keys/`workspace_slug`/`custom_providers`, commented-form keys, single definition) |
| `ledger-lib.sh` | Single home for `dispatch-log.tsv` upkeep (audit-p0 B8): size rotation to `.1.gz`..`.3.gz` under the dispatch-log flock (`LEDGER_ROTATE_BYTES` default 5MiB, invalid fails closed, rotation failure dies before append), best-effort sqlite ticket index `<state>/ledger-index.sqlite3` `dispatch_rows(ticket,lane,ts_epoch,source)` (silent skip without sqlite3 CLI), and `ledger_rows` generation-spanning reader with index-first ticket/review/role lookups + scan fallback; sourced by both writers (`opencode-exec.sh`, remote via `remote-payload.sh`) and readers (`role-scope.sh` delegation, `pr-merge.sh`, `check-pr-provenance.sh`, `audit-lane-dispatch.sh`, `stuck-detect.sh`) |
| `ledger-lib.test.sh` | Offline tests for `ledger-lib.sh` (rotation generations/header/oldest-drop, invalid threshold fail-closed, index schema+queries via real sqlite3 or python stub, reader parity index-vs-fallback on rotated fixture, stuck/audit across generations, local+remote writer integration, sqlite3-absent degradation) |
| `env-lib.sh` | Sourced `load_env_file` parser: env files parsed as DATA (never sourced/eval'd; key regex, first-`=` split, one-layer quote strip, `$(`/backtick rejection, line+key-only errors); used by `opencode-exec.sh`/`gh-agent.sh`/`remote-opencode-exec.sh`/`token-scope-check.sh`, mirrored by `ticket_lib.py` (canonical rules in header) |
| `env-lib.test.sh` | Offline tests for `env-lib.sh` (shared `scripts/env-fixtures/` asserted by shell + python suites: substitution/backtick/bad-key rejection, quoting, CRLF, literal-dollar passthrough) |
| `dispatch-rules.sh` | Shared dispatch validations sourced by `dispatch-guard.sh`/`opencode-exec.sh`/`remote-opencode-exec.sh` (task-class allowlist, lane pairing, flagship reason, model/variant shapes; per-caller differences documented in lib header) |
| `owner-confirm.sh` | Verified owner-confirmation library sourced by `opencode-exec.sh`/`remote-opencode-exec.sh`: accepted comment-URL/shorthand GitHub references verified via `gh api` against the expected repo (free text refused with no gh call; fail-closed on lookup failure; `OWNER_CONFIRM_GH_BIN` test seam) |
| `queue-supervisor.sh` | Sole atomic sidecar writer for spawned executor: write supervisor/executor pid+starttime, install TERM/INT group-kill trap, record `done,0`/`failed,N` outcomes |
| `executor-mode.sh` | Check/ensure local CLI executor mode (`status | ensure-local | stop-local`); supervisor command from `SUPERVISOR_CMD` in `scripts/workspace.conf` (env overrides), default plain `supervisorctl` via PATH, no baked-in privilege escalation |
| `executor-mode.test.sh` | Offline tests for `executor-mode.sh`: `SUPERVISOR_CMD` fixture in stub `workspace.conf` points at the supervisorctl shim; unset-config cases keep unknown pre-state refusing with no stop attempt, stopped makes no stop call, running stops exactly once |
| `check-residue.sh` | Zero-token workspace residue lint (audit-p0 A2): tracked production files (`scripts/*.sh` non-test, `scripts/workspace.conf`, root `*.md`, `docs/*.md`, `RUNBOOKS/*.md`, `.agents/tools/*.md`, skills `SKILL.md`) scanned for internal-host names, hard-coded dsh path, passwordless privilege-escalated supervisor calls, and bracketed FILL placeholders (templates/raw/tests/CHANGELOG excluded; AGENTS.md platform-name + INIT.md Children lines allowlisted, R4 FILL-only — guidance lines lint-clean); exit 0 clean / 1 findings / 2 usage-io |
| `check-residue.test.sh` | Offline tests for `check-residue.sh` (tmp fixture git trees: per-rule FAILs naming rule+file, clean pass, allowlisted line passes, untracked ignored, empty scan exit 2) |
| `state-audit.sh` | Zero-token state-dir self-audit (CHECKS.md U14): unknown dispatch lanes vs `opencode/models/`, malformed dispatch/queue rows, stale queued/running rows (age threshold `STATE_AUDIT_STALE_DAYS` default 7; dead running sidecar pid), queue rows without resolvable brief/args payloads (+ orphan artifacts), orphan `repo-<slug>.lock`s / dead-pid locks; read-only; exit 0 clean-or-absent / 1 findings / 2 usage-io |
| `state-audit.test.sh` | Offline tests for `state-audit.sh` (tmp fixture roots/state dirs: per-kind findings, absent-dir pass, env/CLI precedence, read-only snapshot, real-root no-crash) |
| `executor-preflight.sh` | Executor host preflight (gh auth, node/npm, git checkout, node_modules) + per-repo `VERIFY_CMD_<SLUG>` check from brain `scripts/workspace.conf` (`bash -c` in repo top; unset = skipped pass line, today behavior) |
| `check-model-routing.sh` | Validate `dsh/models/*.yml`/`opencode/models/*.json` + `routing.json` (fail-closed when missing/malformed; orchestrator must match `dsh/models/orchestrator.yml`); enforce cross-family reviewer diversity, `ROUTING.md` table/lane parity, generated-table drift (committed section == `generate-routing-table.sh` output, first-differing-row named), `thinking` variant for opencode lane models matching the `routing.json` `thinking_variant_models` patterns |
| `../routing.json` | Single routing home (repo root): `orchestrator{provider,model,variant}`, `minimal_profile_model`, `flagship_models`, `allowed_providers`, `thinking_variant_models` (required non-empty arrays), `smoke{provider,model}` free exception; read by scripts via `dispatch-rules.sh` cached getters (one jq else python3 call per process; no fallback defaults — missing/malformed config fails closed in `check-model-routing.sh`); orchestrator slug change = edit `routing.json` AND `dsh/models/orchestrator.yml` to match, then regenerate the ROUTING table (`generate-routing-table.sh --write`) |
| `generate-routing-table.sh` | Print the `ROUTING.md` routing table (header + rows) generated from `opencode/models/*.json` lane files + `routing.json` orchestrator row (+ `dsh/models/orchestrator-fallback.yml` fallback rung); `--write` replaces between `<!-- BEGIN GENERATED ROUTING TABLE -->`/`<!-- END GENERATED ROUTING TABLE -->` markers in `ROUTING.md`; no args = stdout; exit 2 on missing/malformed inputs or absent/duplicated markers |
| `check-brief-secrets.sh` | Scan briefs for accidental API keys/tokens/secret literals pre-dispatch |
| `scripted-commit.sh` | Sourced library (`scripted_commit_push`): wrapper-side stage (`git add -A`)/credential-scan/commit/push, model never commits; BOTH scans — staged pre-commit (sibling `check-brief-secrets.sh` on staged diff, then `gitleaks` only if on PATH, version-defensive) + post-commit `gitleaks` range scan of `<base>..HEAD` (base order: recorded `branch.<branch>.opencodeBase` remote ref/sha → `@{upstream}` → `origin/<branch>` → `origin/HEAD` default → empty tree last resort); codes 0 pushed (sha only on stdout), 10 no-changes, 21 credential-blocked (staged-block: no commit, tree dirty unstaged; range-block: local commit kept unpushed, tree clean), 22 wrong-branch, 23 push-failed (local commit kept), 24 other; `scripted_commit_message_of` = `<lane>(<ticket>): sabo dispatch` |
| `check-brief-risk.sh` | Classify brief (stdin) risk LOW/MED/HIGH via dangerous-shell patterns; HIGH exit 3, require a verified owner-confirmation GitHub reference at exec (local + remote); pattern names only, never line content |
| `audit-lane-dispatch.sh` | Zero-token `awk` audit `.opencode-exec/dispatch-log.tsv` flagship overuse/missing reasons (across ledger rotations via `ledger-lib.sh` `ledger_rows`); optional PR provenance check `--repos`/`PROVENANCE_REPOS` |
| `stuck-detect.sh` | Zero-token `awk` stuck-loop scan `dispatch-log.tsv` (across ledger rotations via `ledger-lib.sh` `ledger_rows`): flag ticket+lane pairs repeated >= threshold (default 3) in last window rows (default 20); exit 1 + `STUCK` lines, 0 clean/missing log |
| `quota-meter.sh` | Query rolling 5h/weekly/monthly usage windows (warn at 80%, critical at 95%); `--snapshot FILE` atomically writes TSV cache (`# quota-snapshot<TAB>1` + `ts_epoch/ts_iso/window/percent/resets_at/status`, floored percent) for guard preflight — write failure exits 4, meter failure leaves prior snapshot untouched |
| `token-scope-check.sh` | Agent-token scope verdict writer (one `gh api -i repos/<owner>/<repo>` call, token from env/`gh-agent.env` only, never ambient session); `--snapshot FILE` atomically writes TSV cache (`# token-scope<TAB>1` + `ts_epoch/verdict/kind/bad_scopes`) for guard preflight — exit 0 PASS/WARN, 1 FAIL, 4 no-write (prior snapshot preserved); `TOKEN_SCOPE_GH_BIN` overrides gh |
| `release-guard.sh` | Pre-transport release gate: verify `CHANGELOG.md`, `package.json`, `package-lock.json`, `docs/RELEASE_RUNBOOK.md`, platform `dispatch-log.tsv`; per-repo `RELEASE_CMD_<SLUG>` in brain `scripts/workspace.conf` (run `bash -c` in repo top with `RELEASE_VERSION=<x.y.z>`) replaces only the package version checks, unset = package.json path |
| `check-brain-version.sh` | Brain-native version gate: `VERSION` matches `X.Y.Z` + first `CHANGELOG.md` version heading is `[Unreleased]` or exactly `VERSION` (`--version-file`/`--changelog` overrides; exit 0 ok / 1 mismatch / 2 usage-io fail-closed); rules in `docs/RELEASING.md` |
| `check-skills-drift.sh` | Zero-token skills drift gate (CHECKS.md U15): `.agents/SKILL_SOURCES.md` parity vs skill dirs + row completeness (unverified license = WARN) + `.agents/skills/MANIFEST.sha256` hashes + orphan-file scan (`--root`/`CHECK_SKILLS_DRIFT_ROOT`, `--write-manifest` regenerates manifest; exit 0 clean / 1 drift / 2 usage-io fail-closed) |
| `check-skills-drift.test.sh` | Offline tests for `check-skills-drift.sh` (tmp fixture roots: parity breaks, manifest mismatch/missing, orphan file, empty-license FAIL, unverified-license WARN, `--write-manifest` roundtrip, real-root pass) |
| `pr-create.sh` | Create GitHub PR w/ fail-closed `## Agents & models` provenance footer incl. `- Role: build|designer|tester` (`--role`); enforce role path scope from `.opencode-scope.json` (path-scoped `--builder-dsh` for brain-only PRs) |
| `pr-merge.sh` | Merge dev PR after review: enforce role scope, require green CI rollup + ok review-outcome row bound to head SHA, stamp Reviewer from outcome row, refuse `production` base/bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`), race-guard head SHA |
| `pr-gate.sh` | Shared merge-gate library sourced by `pr-merge.sh`/`auto-merge-deps.sh`: one-call PR detail fetch, green-rollup predicate (SKIPPED counts green), review-outcome ledger lookup |
| `role-scope.sh` | Shared role scope library: `build|designer|tester` glob matching, fail-closed config checks, verdict-ledger lookup for audit-confirmed test bugs (`role_scope_offenders`) |
| `record-verdict.sh` | Single writer audit-confirmed test-bug verdicts (`<state>/verdicts.tsv`); refuse unless `--audit-ref` matches `audits`/`research` dispatch row for ticket; `--note` redactor failure is fail-closed (die 64, no verdict row appended; tool absent/missing registry = passthrough) |
| `secret-registry.sh` | Per-ticket secret registry (`<state>/secrets.tsv`, mode 0600, flock-guarded) + literal longest-first `[REDACTED]` redaction dispatch-log/last-run, verdicts, digest surfaces; encrypted at rest when `secrets.tsv.enc` present (openssl AES-256-CBC pbkdf2, keyfile `~/.config/<slug>/registry.key` operator-created 0600; `encrypt` migration + `rekey --keyfile <new>`; missing key/openssl in encrypted mode dies 64); session text transcripts swept at rest by `opencode-exec.sh` (sqlite `.db` excluded — 0700 dir + gitignored state only, see header KNOWN GAPS) |
| `brain-builder-scope.sh` | Path-scope gate for `dsh / orchestrator / <model>` brain-only builder records (sourced by pr-create/pr-merge/provenance) |
| `check-pr-provenance.sh` | Audit merged PR footers (`--last N <owner/repo>`), fail-closed builder/path/role scope |
| `pr-notify.sh` | Record/send `ACTION` ticket w/ PR URL, 2–3 review-context lines |
| `gh-agent.sh` | Run `gh` as dedicated agent identity from `~/.config/<workspace-slug>/gh-agent.env` |
| `ticket.sh` / `ticket.py` | Create/send/reply/close/list tickets in `TICKETS.json`; `retry` resend failures counted by class (`sends failed=N (transport=T data=D)` summary), exit 1 iff any failed (audit-p0 B4) |
| `tickets-remind.sh` / `tickets_remind.py` | Send one 24h reminder open tickets, mark 72h `stale`; failed unsent/resend + reminder sends counted by class (same summary line), exit 1 iff any failed (audit-p0 B4) |
| `../pyproject.toml` | Root tool-only Python config: ruff (`line-length=120`, lint `select=["E","F"]`, baseline-minimal) + pytest `testpaths=["scripts/tests"]`; no `[build-system]`/`[project]` (scripts are loose modules) |
| `tests/test_ticket_lib.py` | Offline pytest suite: `load_env` parity vs shared `env-fixtures/` (substitution/backtick/bad-key rejection, duplicate last-wins, quote strip), reminder pure helpers (`parse_opened`/`envelope_for`), send-failure classification/counting + nonzero exits (stubbed send, no network); `tests/conftest.py` puts `scripts/` on `sys.path` |
| `tickets-remind.test.sh` | Offline tests for `tickets_remind.py` (unsent→open, idempotent 24h reminder, 72h stale, answered/closed untouched; stubbed send) |
| `auto-merge-deps.sh` | Gate/auto-merge qualifying patch-only dependency PRs on `dev` (dry-run default; `--apply` merge via `pr-merge.sh`; patch-only proven PR diff, dep files only) |
| `autoclose-info-tickets.py` | Auto-close stale `INFO` tickets older 72h (dry-run default; `--apply` closes) |
| `digest.sh` | Run daily/weekly read-only digest in `dsh --profile headless` session (`~/.local/state/<workspace-slug>/digests/`); secret redaction is fail-closed (redactor failure/exit or empty-for-nonempty = no new digest/raw copy, temp+mv only on success, prior files untouched, exit nonzero; prompt includes per-repo queue depth + oldest-ticket age facts (`repo-queue.tsv`)) |
| `condense-context.sh` | Opt-in context condenser: budget-cap oversized dispatch context stdout (passthrough ≤ budget, else head/tail elision/`--summary` content + `raw:`/`digest:` pointer footer); unwired helper, exit 2 usage/io error |
| `remote-opencode-exec.sh` | Thin entry for the optional remote runner client (sources the four `remote-*.sh` libs below into the same shell process; holds usage + `main` dispatch only). Client behavior: remote build leaves changes uncommitted (finish session never prompts model stage/commit/push), wrapper scripted-pushes from the local clone (`OPENCODE_REMOTE_LOCAL_CLONE_DIR`, default clone path; `scripted-commit.sh`, message `<lane>(<ticket>): sabo dispatch`), verifies pushed sha vs remote ref, opens dev PR, read-only `audits`/`architect` allowed, `--no-push` suppresses finish+push+PR; every prompt risk-scanned beside the secret scan (HIGH needs `--owner-confirmation` verified GitHub reference for `--repo`, MED warns); gated sessions end with a strict `SABO_RESULT` marker final line (sha field optional + ignored at finish/push; no marker = transcript hard error), timeout/abort interrupts the session and verifies state, hard max session age `OPENCODE_RUNNER_MAX_SESSION_SEC` (default 3600); optional remote concurrency cap `OPENCODE_RUNNER_MAX_CONCURRENT` (unset = uncapped, slot lockfiles in `OPENCODE_RUNNER_LOCK_DIR`, over-cap refuses exit 1 never queues, invalid exits 64) (`.agents/tools/REMOTE_RUNNER.md`) |
| `remote-api.sh` | Sourced lib for `remote-opencode-exec.sh`: runner config/URL gate (`validate_runner_url`), auth headers + curl wrappers (`api_get`/`api_post`), session create, poll/wait/interrupt, permission/form checks + manual replies, `SABO_RESULT` marker parsing, per-repo/slot lock helpers (one shell process; lock FDs shared) |
| `remote-payload.sh` | Sourced lib for `remote-opencode-exec.sh` (payload/config seam split from `remote-api.sh`, audit-p0 B6): prompt secret/risk gates, pure request-body builders + body-only session-setup senders, reply-text parsing, model/variant/lane resolution, lane task header, dispatch-log/last-run/transcript state helpers |
| `remote-push.sh` | Sourced lib for `remote-opencode-exec.sh`: push flow — finish session in the main clone, strict marker gate, `scripted_remote_push` via `scripted-commit.sh`, pushed-SHA verification, dev-PR open/reuse — plus `cmd_run` |
| `remote-maintenance.sh` | Sourced lib for `remote-opencode-exec.sh`: `fetch_diff`, fetch-repo session, main-dir prep (branch/ref/prompt/path+branch verification), `cmd_health`/`cmd_fetch`/`cmd_review_handoff` |
| `gsc.sh` | Optional Google Search Console CLI wrapper (`.agents/tools/GSC.md`) |
| `doctor.sh` | Operator readiness: binaries+versions, git identity, `workspace.conf`, lane files, core exec bits, harness pins (`HARNESS_*_PIN`; unset=WARN), offline secret-registry encryption check (plaintext-without-`.enc` or `.enc`-without-keyfile = WARN), `placeholders` check (root brain docs + `RUNBOOKS/*.md`, INIT.md excluded human-owned: instantiated workspace — slug differs from template slug or uncommented service line — FAILs on unfilled FILL + `(populate during SETUP.md:` guidance markers, template clone WARNs); `--json`, opt-in `--network` (executor-preflight + token-scope verdict via `token-scope-check.sh`; offline token-scope=WARN skipped); routing parity delegated to `check-model-routing.sh`; exit 0/1/2 |
| `doctor.test.sh` | Offline tests for `doctor.sh` (PATH-shim binaries, fixture conf/pins, `--json` parse, missing binary/conf failures) |
| `demo.sh` | Deterministic offline two-repo demo (`examples/demo-platform/`, `--keep-workdir`): REAL init/intake/preflight/critic/site-build steps, STUB-labelled dispatch one-line fix; no network/keys/model calls |
| `demo.test.sh` | Offline tests for `demo.sh` (runs twice: markers/honesty labels, cli fail-then-pass evidence, `workspace.conf` on disk, elapsed <60s) |
| `sabo` | SABO (Super Agent Brain Orchestrating Platform) front-door wrapper only — `version` prints `VERSION`, `init`/`doctor`/`demo` exec `scripts/<name>.sh` with verbatim arg passthrough, `help`/`-h`/`--help` usage; no logic, no installer (clone-local `./scripts/sabo`, optional symlink `ln -s <clone>/scripts/sabo ~/bin/sabo`); symlink-safe ROOT via `readlink -f` |
| `sabo.test.sh` | Offline tests for `sabo` (version == `VERSION`, help strings, no-args/unknown exit 2, `doctor --json` passthrough parse, `init --dry-run` plan markers, symlink `version`) |
| `run-tests.sh` | Run full offline deterministic suite (zero API keys/network) + Python parity (`ruff check scripts`, `pytest -q` on `scripts/tests`) only when binaries present (skip-with-note when absent; S8 timeout wrapper applies); wired CI `.github/workflows/offline-suite.yml` PRs/pushes `main`/`dev` (CI installs pinned `ruff==0.17.8`/`pytest==9.2.0`; parity runs inside `run-tests.sh` after the shell suites, under the timeout wrapper) |
| `generate-suite-list.sh` | Emit generated offline-suite table (same discovery as `run-tests.sh`: explicit `check-model-routing.sh` + `scripts/*.test.sh` `scripts/test-*.sh` `scripts/tests/test-*.sh` globs; purpose = first sentence of joined first 3 header comment lines, fallback basename); stdout = section, `--write` replaces between `<!-- BEGIN GENERATED SUITES -->`/`<!-- END GENERATED SUITES -->` in this file |
| `generate-suite-list.test.sh` | Offline drift guard for `generate-suite-list.sh` (committed section == generator output, `--write` round-trip, unknown-arg/empty-discovery fail loud) |
| `role-scope.test.sh` | Offline tests for `role-scope.sh` (roles, scope config, offenders, verdict ledger) |
| `check-adr-refs.test.sh` | Offline test: fail stale ADR-0xx refs, verify referenced ADR files exist |

## Offline suites (generated)

Generated by `scripts/generate-suite-list.sh` (same discovery as `run-tests.sh`). Do not edit rows by hand — run `bash scripts/generate-suite-list.sh --write`. Drift guard: `scripts/generate-suite-list.test.sh`.

<!-- BEGIN GENERATED SUITES -->
| Suite | Purpose |
|---|---|
| `scripts/check-model-routing.sh` | Validate model routing files for both seats. |
| `scripts/audit-lane-dispatch.test.sh` | Offline tests for scripts/audit-lane-dispatch.sh. |
| `scripts/auto-merge-deps.test.sh` | Offline tests for scripts/auto-merge-deps.sh (A3). |
| `scripts/autoclose-info-tickets.test.sh` | Offline tests for scripts/autoclose-info-tickets.py (A4). |
| `scripts/check-adr-refs.test.sh` | Offline test: stale ADR-0xx references never come back; zero-worktree ADR is ADR-009 everywhere. |
| `scripts/check-brain-version.test.sh` | Tests for scripts/check-brain-version.sh. |
| `scripts/check-brief-risk.test.sh` | Tests for scripts/check-brief-risk.sh. |
| `scripts/check-brief-secrets.test.sh` | Tests for scripts/check-brief-secrets.sh. |
| `scripts/check-model-routing.test.sh` | Offline tests for scripts/check-model-routing.sh. |
| `scripts/check-residue.test.sh` | Offline tests for scripts/check-residue.sh: fixture git trees in tmp only (tracked-file basis via git ls-files; untracked files ignored). |
| `scripts/check-skills-drift.test.sh` | Offline tests for scripts/check-skills-drift.sh. |
| `scripts/condense-context.test.sh` | Offline tests for scripts/condense-context.sh: local files only, no network. |
| `scripts/demo.test.sh` | Offline tests for scripts/demo.sh: run it twice (determinism), assert step markers + honesty labels, fail-then-pass evidence, <60s runtime. |
| `scripts/digest.test.sh` | Offline tests for scripts/digest.sh: DSH_BIN stub only (no dsh, no network). |
| `scripts/dispatch-guard.test.sh` | Offline tests for scripts/dispatch-guard.sh. |
| `scripts/doctor.test.sh` | Offline tests for scripts/doctor.sh: PATH-shim fake binaries only (no real dsh/opencode, no network). |
| `scripts/env-lib.test.sh` | Offline tests for scripts/env-lib.sh (env files parsed as data). |
| `scripts/executor-mode.test.sh` | Offline tests for scripts/executor-mode.sh: web_stop refuses when the pre-stop supervisor state is unknown. |
| `scripts/executor-preflight.test.sh` | Tests for scripts/executor-preflight.sh. |
| `scripts/generate-suite-list.test.sh` | Offline tests for scripts/generate-suite-list.sh. |
| `scripts/init.test.sh` | Offline tests for scripts/init.sh + bootstrap.sh upgrade: local tmp fixtures only, no network (fake remotes never contacted; bootstrap uses a local file:// bare remote). |
| `scripts/ledger-lib.test.sh` | Offline tests for scripts/ledger-lib.sh (audit-p0 B8, IDEA-066/P1-5 PF3): size rotation (generations capped at 3, |
| `scripts/opencode-exec.test.sh` | Offline tests for scripts/opencode-exec.sh using a stub OPENCODE_BIN. |
| `scripts/pr-notify.test.sh` | Offline tests for scripts/pr-notify.sh: GH_AGENT stub + ticket.py stub. |
| `scripts/queue-pump.test.sh` | Offline tests for scripts/queue-pump.sh. |
| `scripts/quota-meter.test.sh` | Offline tests for scripts/quota-meter.sh: stub curl only (no network). |
| `scripts/release-guard.test.sh` | Fixture matrix for scripts/release-guard.sh. |
| `scripts/repo-queue.test.sh` | Offline tests for scripts/repo-queue.sh. |
| `scripts/role-scope.test.sh` | Offline tests for scripts/role-scope.sh (path-scope gate library). |
| `scripts/sabo.test.sh` | Offline tests for scripts/sabo: version/help/exit codes, init/doctor passthrough, and ROOT resolution through a symlink. |
| `scripts/scripted-commit.test.sh` | Tests for scripts/scripted-commit.sh (audit-p0 G7). |
| `scripts/secret-registry.test.sh` | Offline tests for scripts/secret-registry.sh. |
| `scripts/state-audit.test.sh` | Offline tests for scripts/state-audit.sh: fixture state dirs in tmp only (per-check findings, absent-dir pass, real-root no-crash). |
| `scripts/stuck-detect.test.sh` | Offline tests for scripts/stuck-detect.sh. |
| `scripts/test-executor-mode.sh` | Offline tests for executor-mode.sh. |
| `scripts/test-pr-provenance.sh` | Offline tests for pr-create.sh gate, pr-merge.sh, check-pr-provenance.sh. |
| `scripts/test-remote-api.test.sh` | Offline fixture tests for the remote API seam: URL gate, auth, session create/poll/wait/interrupt, permission/form gates, marker protocol, locks/slots, prompt secret/risk gates, lock-FD inheritance. |
| `scripts/test-remote-maintenance.test.sh` | Offline fixture tests for the remote maintenance seam: review-handoff, fetch surfaces, and the hostile-fixture fail-closed surfaces (session create, poll, permission/form gate, fetch, handoff, diff). |
| `scripts/test-remote-push.test.sh` | Offline fixture tests for the remote push seam: main-dir flow and prep, build-run dispatch gates, finish session -> marker -> scripted push -> verify -> dev PR, and the G7 scripted-push integration. |
| `scripts/tests/test-opencode-exec-lock.sh` | Tests for the local worker slot locks in scripts/opencode-exec.sh. |
| `scripts/tests/test-orchestrator-guard.sh` | Tests for scripts/orchestrator-governor.sh and scripts/orchestrator-jobs.sh. |
| `scripts/ticket-lib.test.sh` | Offline tests for scripts/ticket_lib.py notify-token handling. |
| `scripts/tickets-remind.test.sh` | Offline tests for scripts/tickets_remind.py: unsent->open transition, one 24h reminder (idempotent), 72h stale transition, answered/closed tickets get nothing. |
| `scripts/token-scope-check.test.sh` | Offline tests for scripts/token-scope-check.sh: stub gh via TOKEN_SCOPE_GH_BIN only (no network, no real gh). |
<!-- END GENERATED SUITES -->

## Running the offline test suite

Every core guard/queue script ships offline unit test suite. Run all:

```sh
bash scripts/run-tests.sh
```

Or run each suite directly:

```sh
bash scripts/check-model-routing.sh
bash scripts/dispatch-guard.test.sh
bash scripts/opencode-exec.test.sh
bash scripts/repo-queue.test.sh
bash scripts/queue-pump.test.sh
bash scripts/release-guard.test.sh
bash scripts/check-brief-secrets.test.sh
bash scripts/executor-preflight.test.sh
bash scripts/test-executor-mode.sh
bash scripts/test-remote-api.test.sh
bash scripts/test-remote-push.test.sh
bash scripts/test-remote-maintenance.test.sh
bash scripts/auto-merge-deps.test.sh
bash scripts/autoclose-info-tickets.test.sh
bash scripts/check-model-routing.test.sh
bash scripts/role-scope.test.sh
bash scripts/check-adr-refs.test.sh
bash scripts/test-pr-provenance.sh
bash scripts/ticket-lib.test.sh
bash scripts/tickets-remind.test.sh
bash scripts/tests/test-opencode-exec-lock.sh
bash scripts/tests/test-orchestrator-guard.sh
bash scripts/audit-lane-dispatch.test.sh
bash scripts/quota-meter.test.sh
bash scripts/pr-notify.test.sh
bash scripts/digest.test.sh
bash scripts/doctor.test.sh
bash scripts/check-brain-version.test.sh
bash scripts/demo.test.sh
bash scripts/sabo.test.sh
```
