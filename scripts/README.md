# scripts/ - Deterministic helpers

> Scripts produce deterministic FACTS, enforce hard guardrails — LLM seats never burn tokens/bypass policy. `digest.sh` sole read-only exception: launches headless read-only orchestrator digest session.

| Script | Purpose |
|---|---|
| `bootstrap.sh` | Clone/fetch all repos listed in `scripts/workspace.conf` (plain git clones, never submodules); then warn-only `doctor.sh` if present, informational `init.sh --dry-run` plan, next-step pointers |
| `init.sh` | Non-interactive workspace init (`--dir`, `--dry-run`): detect child service repos, write `scripts/workspace.conf` (commented-form `# WORKSPACE_SLUG=<slug>` parsed by `conf-lib.sh`, `dir|remote` / `FILL` lines, `.bak` on change) + append child names to `.gitignore`; idempotent, never prompts |
| `init.test.sh` | Offline tests for `init.sh` + bootstrap upgrade (tmp fixtures, local `file://` bare remote, dry-run/idempotency/`.bak` checks) |
| `dsh-orchestrator.sh` | Load provider keys from `~/.local/share/opencode/auth.json`, `cd` workspace root, launch `dsh` with `dsh/models/orchestrator.yml` (or `--fallback`) |
| `opencode-exec.sh` | Isolate executor state per ticket, verify clean main-dir checkout, safe-attach `opencode/<ticket>`, run `opencode run` with lane model |
| `dispatch-guard.sh` | Pre-dispatch gate: validate lane, ticket, task-class, dir/repo, reviewer discipline, flagship reason, smoke-then-batch |
| `orchestrator-governor.sh` | Classify intended orchestrator action (`read-only|merge|transport` allowed w/ dispatch-log evidence for merge/transport; `task|owner-only` denied, exit 64) |
| `orchestrator-jobs.sh` | Single-local executor job ledger (`record`, `list`, `clear`) |
| `main-dir.sh` | Validate dispatch path registered service main checkout (`scripts/workspace.conf`) or workspace root (`platform`) |
| `repo-queue.sh` | Per-repo dispatch queue (`flock`-guarded TSV + brief/args files, reviews first) |
| `queue-pump.sh` | Cron entrypoint draining `repo-queue.tsv` one ticket/time, 500MB free-memory floor |
| `queue-lib.sh` | Shared queue helpers sourced by `repo-queue.sh` + `queue-pump.sh` (`queue_slug` payload-path rule, single definition) |
| `conf-lib.sh` | Shared `workspace.conf` readers sourced by executor scripts (`conf_value`/`workspace_slug`/`custom_providers`, commented-form keys, single definition) |
| `dispatch-rules.sh` | Shared dispatch validations sourced by `dispatch-guard.sh`/`opencode-exec.sh`/`remote-opencode-exec.sh` (task-class allowlist, lane pairing, flagship reason, model/variant shapes; per-caller differences documented in lib header) |
| `queue-supervisor.sh` | Sole atomic sidecar writer for spawned executor: write supervisor/executor pid+starttime, install TERM/INT group-kill trap, record `done,0`/`failed,N` outcomes |
| `executor-mode.sh` | Check/ensure local CLI executor mode (`status | ensure-local | stop-local`) |
| `executor-preflight.sh` | Remote-first health probe + local fallback preflight |
| `check-model-routing.sh` | Validate `dsh/models/*.yml`/`opencode/models/*.json`; enforce cross-family reviewer diversity, `ROUTING.md` table/lane parity, `thinking` variant for `minimax-m3.1-flash` in opencode |
| `check-brief-secrets.sh` | Scan briefs for accidental API keys/tokens/secret literals pre-dispatch |
| `check-brief-risk.sh` | Classify brief (stdin) risk LOW/MED/HIGH via dangerous-shell patterns; HIGH exit 3, require owner confirmation at exec; pattern names only, never line content |
| `audit-lane-dispatch.sh` | Zero-token `awk` audit `.opencode-exec/dispatch-log.tsv` flagship overuse/missing reasons; optional PR provenance check `--repos`/`PROVENANCE_REPOS` |
| `stuck-detect.sh` | Zero-token `awk` stuck-loop scan `dispatch-log.tsv`: flag ticket+lane pairs repeated >= threshold (default 3) in last window rows (default 20); exit 1 + `STUCK` lines, 0 clean/missing log |
| `quota-meter.sh` | Query rolling 5h/weekly/monthly usage windows (warn at 80%, critical at 95%) |
| `release-guard.sh` | Pre-transport release gate: verify `CHANGELOG.md`, `package.json`, `package-lock.json`, `docs/RELEASE_RUNBOOK.md`, platform `dispatch-log.tsv` |
| `check-brain-version.sh` | Brain-native version gate: `VERSION` matches `X.Y.Z` + first `CHANGELOG.md` version heading is `[Unreleased]` or exactly `VERSION` (`--version-file`/`--changelog` overrides; exit 0 ok / 1 mismatch / 2 usage-io fail-closed); rules in `docs/RELEASING.md` |
| `pr-create.sh` | Create GitHub PR w/ fail-closed `## Agents & models` provenance footer incl. `- Role: build|designer|tester` (`--role`); enforce role path scope from `.opencode-scope.json` (path-scoped `--builder-dsh` for brain-only PRs) |
| `pr-merge.sh` | Merge dev PR after review: enforce role scope, stamp Reviewer, refuse `production` base/bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`), race-guard head SHA |
| `role-scope.sh` | Shared role scope library: `build|designer|tester` glob matching, fail-closed config checks, verdict-ledger lookup for audit-confirmed test bugs (`role_scope_offenders`) |
| `record-verdict.sh` | Single writer audit-confirmed test-bug verdicts (`<state>/verdicts.tsv`); refuse unless `--audit-ref` matches `audits`/`research` dispatch row for ticket |
| `secret-registry.sh` | Per-ticket secret registry (`<state>/secrets.tsv`, mode 0600, flock-guarded) + literal longest-first `[REDACTED]` redaction dispatch-log/last-run, verdicts, digest surfaces |
| `brain-builder-scope.sh` | Path-scope gate for `dsh / orchestrator / <model>` brain-only builder records (sourced by pr-create/pr-merge/provenance) |
| `check-pr-provenance.sh` | Audit merged PR footers (`--last N <owner/repo>`), fail-closed builder/path/role scope |
| `pr-notify.sh` | Record/send `ACTION` ticket w/ PR URL, 2–3 review-context lines |
| `gh-agent.sh` | Run `gh` as dedicated agent identity from `~/.config/<workspace-slug>/gh-agent.env` |
| `ticket.sh` / `ticket.py` | Create/send/reply/close/list tickets in `TICKETS.json` |
| `tickets-remind.sh` / `tickets_remind.py` | Send one 24h reminder open tickets, mark 72h `stale` |
| `tickets-remind.test.sh` | Offline tests for `tickets_remind.py` (unsent→open, idempotent 24h reminder, 72h stale, answered/closed untouched; stubbed send) |
| `auto-merge-deps.sh` | Gate/auto-merge qualifying patch-only dependency PRs on `dev` (dry-run default; `--apply` merge via `pr-merge.sh`; patch-only proven PR diff, dep files only) |
| `autoclose-info-tickets.py` | Auto-close stale `INFO` tickets older 72h (dry-run default; `--apply` closes) |
| `digest.sh` | Run daily/weekly read-only digest in `dsh --profile headless` session (`~/.local/state/<workspace-slug>/digests/`) |
| `condense-context.sh` | Opt-in context condenser: budget-cap oversized dispatch context stdout (passthrough ≤ budget, else head/tail elision/`--summary` content + `raw:`/`digest:` pointer footer); unwired helper, exit 2 usage/io error |
| `remote-opencode-exec.sh` | Optional remote runner client: remote build commit+push `opencode/<ticket>`, open dev PR, read-only `audits`/`architect` allowed, `--no-push` suppress push+PR (`.agents/tools/REMOTE_RUNNER.md`) |
| `gsc.sh` | Optional Google Search Console CLI wrapper (`.agents/tools/GSC.md`) |
| `doctor.sh` | Operator readiness: binaries+versions, git identity, `workspace.conf`, lane files, core exec bits, harness pins (`HARNESS_*_PIN`; unset=WARN); `--json`, opt-in `--network` (executor-preflight); routing parity delegated to `check-model-routing.sh`; exit 0/1/2 |
| `doctor.test.sh` | Offline tests for `doctor.sh` (PATH-shim binaries, fixture conf/pins, `--json` parse, missing binary/conf failures) |
| `demo.sh` | Deterministic offline two-repo demo (`examples/demo-platform/`, `--keep-workdir`): REAL init/intake/preflight/critic/site-build steps, STUB-labelled dispatch one-line fix; no network/keys/model calls |
| `demo.test.sh` | Offline tests for `demo.sh` (runs twice: markers/honesty labels, cli fail-then-pass evidence, `workspace.conf` on disk, elapsed <60s) |
| `sabo` | SABO (Super Agent Brain Orchestrating) front-door wrapper only — `version` prints `VERSION`, `init`/`doctor`/`demo` exec `scripts/<name>.sh` with verbatim arg passthrough, `help`/`-h`/`--help` usage; no logic, no installer (clone-local `./scripts/sabo`, optional symlink `ln -s <clone>/scripts/sabo ~/bin/sabo`); symlink-safe ROOT via `readlink -f` |
| `sabo.test.sh` | Offline tests for `sabo` (version == `VERSION`, help strings, no-args/unknown exit 2, `doctor --json` passthrough parse, `init --dry-run` plan markers, symlink `version`) |
| `run-tests.sh` | Run full offline deterministic suite (zero API keys/network); wired CI `.github/workflows/offline-suite.yml` PRs/pushes `main`/`dev` |
| `role-scope.test.sh` | Offline tests for `role-scope.sh` (roles, scope config, offenders, verdict ledger) |
| `check-adr-refs.test.sh` | Offline test: fail stale ADR-0xx refs, verify referenced ADR files exist |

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
bash scripts/test-remote-opencode-exec.sh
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
