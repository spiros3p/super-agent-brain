# scripts/ - Deterministic helpers

> Scripts produce deterministic FACTS and enforce hard guardrails so the LLM seats never burn tokens or bypass policy. `digest.sh` is the one read-only exception: it launches a headless read-only orchestrator digest session.

| Script | Purpose |
|---|---|
| `bootstrap.sh` | Clone or fetch all service repos listed in `scripts/workspace.conf` (plain git clones, never submodules) |
| `dsh-orchestrator.sh` | Load provider keys from `~/.local/share/opencode/auth.json`, `cd` to workspace root, launch `dsh` with `dsh/models/orchestrator.yml` (or `--fallback`) |
| `opencode-exec.sh` | Isolate executor state per ticket, verify clean main-dir checkout, safe-attach `opencode/<ticket>`, run `opencode run` with the lane's model |
| `dispatch-guard.sh` | Pre-dispatch gate: validates lane, ticket, task-class, dir/repo, reviewer discipline, flagship reason, smoke-then-batch |
| `orchestrator-governor.sh` | Classify intended orchestrator action (`read-only|merge|transport` allowed with dispatch-log evidence for merge/transport; `task|owner-only` denied with exit 64) |
| `orchestrator-jobs.sh` | Single-local executor job ledger (`record`, `list`, `clear`) |
| `main-dir.sh` | Validate that a dispatch path is a registered service main checkout (`scripts/workspace.conf`) or the workspace root (`platform`) |
| `repo-queue.sh` | Per-repo dispatch queue (`flock`-guarded TSV + brief/args files, reviews sorted first) |
| `queue-pump.sh` | Cron entrypoint draining `repo-queue.tsv` one ticket at a time with a 500MB free-memory floor |
| `queue-lib.sh` | Shared queue helpers sourced by `repo-queue.sh` + `queue-pump.sh` (`queue_slug` payload-path rule, single definition) |
| `conf-lib.sh` | Shared `workspace.conf` readers sourced by executor scripts (`conf_value`/`workspace_slug`/`custom_providers`, commented-form keys, single definition) |
| `dispatch-rules.sh` | Shared dispatch validations sourced by `dispatch-guard.sh`/`opencode-exec.sh`/`remote-opencode-exec.sh` (task-class allowlist, lane pairing, flagship reason, model/variant shapes; per-caller intentional differences documented in the lib header) |
| `queue-supervisor.sh` | Sole atomic sidecar writer for a spawned executor: writes supervisor/executor pid+starttime, installs TERM/INT group-kill trap, records `done,0` / `failed,N` outcomes |
| `executor-mode.sh` | Check/ensure local CLI executor mode (`status | ensure-local | stop-local`) |
| `executor-preflight.sh` | Remote-first health probe with local fallback preflight |
| `check-model-routing.sh` | Validate `dsh/models/*.yml` and `opencode/models/*.json`; enforce cross-family reviewer diversity, `ROUTING.md` table/lane parity, and `thinking` variant for `minimax-m3.1-flash` in opencode |
| `check-brief-secrets.sh` | Scan task briefs for accidental API keys, tokens, or secret literals before dispatch |
| `check-brief-risk.sh` | Classify brief (stdin) risk LOW/MED/HIGH by dangerous-shell patterns; HIGH exits 3 and requires owner confirmation at exec; pattern names only, never line content |
| `audit-lane-dispatch.sh` | Zero-token `awk` audit of `.opencode-exec/dispatch-log.tsv` for flagship overuse or missing reasons; optional PR provenance check with `--repos` / `PROVENANCE_REPOS` |
| `stuck-detect.sh` | Zero-token `awk` stuck-loop scan of `dispatch-log.tsv`: flags ticket+lane pairs repeated >= threshold (default 3) in the last window rows (default 20); exit 1 + `STUCK` lines, 0 clean/missing log |
| `quota-meter.sh` | Query rolling 5h/weekly/monthly usage windows (warn at 80%, critical at 95%) |
| `release-guard.sh` | Pre-transport release gate: verifies `CHANGELOG.md`, `package.json`, `package-lock.json`, `docs/RELEASE_RUNBOOK.md`, and platform `dispatch-log.tsv` |
| `pr-create.sh` | Create a GitHub PR with the fail-closed `## Agents & models` provenance footer including `- Role: build|designer|tester` (`--role`); enforces role path scope from `.opencode-scope.json` (path-scoped `--builder-dsh` for brain-only PRs) |
| `pr-merge.sh` | Merge a dev PR after review: enforces role scope, stamps Reviewer, refuses `production` base and bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`), race guard on head SHA |
| `role-scope.sh` | Shared role scope library: `build|designer|tester` glob matching, fail-closed config checks, verdict-ledger lookup for audit-confirmed test bugs (`role_scope_offenders`) |
| `record-verdict.sh` | Single writer for audit-confirmed test-bug verdicts (`<state>/verdicts.tsv`); refuses unless `--audit-ref` matches an `audits`/`research` dispatch row for the ticket |
| `secret-registry.sh` | Per-ticket secret registry (`<state>/secrets.tsv`, mode 0600, flock-guarded) plus literal longest-first `[REDACTED]` redaction for the dispatch-log/last-run, verdicts, and digest surfaces |
| `brain-builder-scope.sh` | Path-scope gate for `dsh / orchestrator / <model>` brain-only builder records (sourced by pr-create/pr-merge/provenance) |
| `check-pr-provenance.sh` | Audit merged PR footers (`--last N <owner/repo>`) with fail-closed builder/path/role scope |
| `pr-notify.sh` | Record/send an `ACTION` ticket with the PR URL and 2–3 lines of review context |
| `gh-agent.sh` | Run `gh` as the dedicated agent machine identity from `~/.config/<workspace-slug>/gh-agent.env` |
| `ticket.sh` / `ticket.py` | Create, send, reply, close, and list tickets in `TICKETS.json` |
| `tickets-remind.sh` / `tickets_remind.py` | Send one 24h reminder for open tickets and mark 72h tickets `stale` |
| `tickets-remind.test.sh` | Offline tests for `tickets_remind.py` (unsent→open, idempotent 24h reminder, 72h stale, answered/closed untouched; stubbed send) |
| `auto-merge-deps.sh` | Gate and auto-merge qualifying patch-only dependency PRs on `dev` (dry-run default, `--apply` merges via `pr-merge.sh`; patch-only proven from the PR diff, dep files only) |
| `autoclose-info-tickets.py` | Auto-close stale `INFO` tickets older than 72h (dry-run default, `--apply` closes) |
| `digest.sh` | Run daily/weekly read-only digest in a `dsh --profile headless` session (`~/.local/state/<workspace-slug>/digests/`) |
| `condense-context.sh` | Opt-in context condenser: budget-cap oversized dispatch context to stdout (passthrough ≤ budget, else head/tail elision or `--summary` content, plus `raw:`/`digest:` pointer footer); unwired helper, exit 2 on usage/io error |
| `remote-opencode-exec.sh` | Optional remote runner client: remote build commits+pushes `opencode/<ticket>` and opens the dev PR, read-only `audits`/`architect` allowed, `--no-push` suppresses push+PR (`.agents/tools/REMOTE_RUNNER.md`) |
| `gsc.sh` | Optional Google Search Console CLI wrapper (`.agents/tools/GSC.md`) |
| `run-tests.sh` | Run the full offline deterministic suite (zero API keys/network); wired into CI `.github/workflows/offline-suite.yml` on PRs and pushes to `main`/`dev` |
| `role-scope.test.sh` | Offline tests for `role-scope.sh` (roles, scope config, offenders, verdict ledger) |
| `check-adr-refs.test.sh` | Offline test: fails on stale ADR-0xx refs and verifies referenced ADR files exist |

## Running the offline test suite

Every core guard and queue script ships with an offline unit test suite. Run all of it with:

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
```
