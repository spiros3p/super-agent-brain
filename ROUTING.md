# ROUTING.md - Harness seats, model routing, fallbacks, quotas

> **Default rule: predictable cost, zero surprise API spend.** Default template uses OpenCode Go Plus, free OpenCode Zen, free NVIDIA NIM endpoints. During `SETUP.md`, keep defaults or customize harnesses, providers, per-lane models.

> **Routing config single home**: `routing.json` (repo root) holds the orchestrator slug, verified-minimal model, flagship patterns, allowed providers, `thinking_variant_models` (required non-empty arrays: `flagship_models`, `allowed_providers`, `thinking_variant_models`) and the smoke exception. Scripts read it (one jq if present, else python3, call per process; getters return empty on missing/malformed config, no fallback defaults); `scripts/check-model-routing.sh` fails closed when it is missing/malformed. An orchestrator slug change edits `routing.json` AND `dsh/models/orchestrator.yml` to match (two-file mirror, equality enforced by the checker). The routing table below is generated — regenerate with `bash scripts/generate-routing-table.sh --write` after editing lane files or `routing.json`.

## Seats (Harnesses)

- **Orchestrator seat (default: `dsh` (DeepSeek Harness))** - web/tui session at platform root, started with `scripts/dsh-orchestrator.sh` (applies `dsh/models/orchestrator.yml`).
  - Default loop model: `opencode-go/deepseek-v4.1-flash` (`reasoningEffort: high`).
  - Fallback loop model: `nvidia/minimaxai/minimax-m3.1-flash` (`reasoningEffort: high`) via `scripts/dsh-orchestrator.sh --fallback` (patch `dsh/models/orchestrator-fallback.yml`); then queue.
  - Headless read-only digest: `dsh --profile headless` via `dsh/models/digest.yml`.
- **Executor seat (default: `opencode`)** - invoked via `scripts/opencode-exec.sh`. Each routing rung uses JSON lane file in `opencode/models/<lane>.json`.
  - Build, designer, tester lanes use built-in `build` agent (file edits + bash enabled).
  - Review, planning, decision, audit lanes use built-in `plan` agent (edit denied built-in, shell + grep denied via injected `OPENCODE_CONFIG_CONTENT` in `opencode-exec.sh` with sensitive env reads denied — env contents unreachable (read denied, shell denied, grep denied); read/glob/skill/question + webfetch/websearch allowed, so reviewers navigate via the brief's diff/file list; post-run HEAD/content-digest integrity check (tracked diff + untracked contents) fails a plan run that changed the checkout; `GH_TOKEN` stripped from all model children; all lanes spawn `opencode run --standalone` (private server per spawn) so injected config + stripped env reach the model process).
  - Designer and tester: editing roles, exclusive task classes and path scope (`.opencode-scope.json`); both stay local (never remote).

> **Customizing harnesses and models**: edit `dsh/models/*.yml` and `opencode/models/*.json` (or ask setup agent during `SETUP.md` Phase 2), then run `scripts/check-model-routing.sh` verify provider rules, reviewer-builder family diversity, table matches lane files.

## Routing table

<!-- BEGIN GENERATED ROUTING TABLE -->
| Role | Seat / agent | Default | Fallback 1 | Fallback 2 / terminal |
|---|---|---|---|---|
| Orchestrator loop | dsh | `opencode-go/deepseek-v4.1-flash` high | `nvidia/minimaxai/minimax-m3.1-flash` high | queue |
| Hard planning | opencode `plan` | `opencode-go/kimi-k3.2-flash` max | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
| Structured decisions | opencode `plan` | `opencode-go/kimi-k3.2-flash` max | `nvidia/minimaxai/minimax-m3.1-flash` thinking | queue |
| Audits | opencode `plan` | `opencode-go/muse-ember-1.1` high | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
| Build | opencode `build` | `opencode-go/muse-ember-1.1` high | `nvidia/stepfun-ai/step-5-preview` high | queue |
| Designer | opencode `build` | `opencode-go/deepseek-v4.1-flash` high | `nvidia/z-ai/glm-5.3-flash` high | queue |
| Tester | opencode `build` | `opencode-go/muse-ember-1.1` high | `nvidia/minimaxai/minimax-m3.1-flash` thinking | queue |
| Architect | opencode `build` | `opencode-go/kimi-k3.2-flash` max | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
| Review | opencode `plan` | `opencode-go/glm-5.3-flash` high | `nvidia/minimaxai/minimax-m3.1-flash` thinking | queue |
| SEO / business | opencode `build` | `opencode-go/deepseek-v4.1-flash` high | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
<!-- END GENERATED ROUTING TABLE -->

**Smoke lane**: `opencode/models/smoke.json` is the Go-subscription `plan` lane (`opencode-go/deepseek-v4.1-flash`, max) for setup/boot checks (switched from free-Zen 2026-12-29 — free endpoint stopped accepting calls). New scope runs `smoke` first, then batch with `--batch`.

**Reviewer diversity (`DECISIONS/ADR-005-reviewer-diversity.md`)**: reviewer must come from different model family than builder. Skip fallback rung matching builder's family. Review executor uses read-only `plan` agent: comments, never edits.

**Lane files**: each opencode row maps to `opencode/models/<lane>.json` (default) and `<lane>-fallback.json` (fallback 1). Lane file declares `agent`, `model`, `variant`. `scripts/check-model-routing.sh` fails if table and lane files disagree.

## Verified-minimal profile

Definition: every routing-table lane resolves to the dsh orchestrator model `opencode-go/deepseek-v4.1-flash` (high); fallback chains unchanged per lane (Fallback 1 / queue in the routing table above). Smoke lane is the exception — `opencode-go/deepseek-v4.1-flash` (max), not part of the minimal profile. Use for new clones / endpoint verification; richer per-lane routing above stays default. Orchestrator loop already defaults to this model, so the profile lists the opencode lanes only. Opt-in endpoint probe (manual, unauthenticated; any HTTP status = reachable; unset = offline, unchanged): `ALLOW_NETWORK=1 bash scripts/check-model-routing.sh`. Probe endpoints and overrides live in that checker.

This profile maps every lane (including review) to one model and is therefore NOT cross-family-diversity-compliant — endpoint-verification profile only; shipped defaults (routing table) remain the diversity-checked configuration.

| Lane | Minimal model |
|---|---|
| Hard planning | `opencode-go/deepseek-v4.1-flash` |
| Structured decisions | `opencode-go/deepseek-v4.1-flash` |
| Audits | `opencode-go/deepseek-v4.1-flash` |
| Build | `opencode-go/deepseek-v4.1-flash` |
| Designer | `opencode-go/deepseek-v4.1-flash` |
| Tester | `opencode-go/deepseek-v4.1-flash` |
| Architect | `opencode-go/deepseek-v4.1-flash` |
| Review | `opencode-go/deepseek-v4.1-flash` |
| SEO / business | `opencode-go/deepseek-v4.1-flash` |

Per-slug verification (distinct slugs in routing table above, Default + Fallback 1). Status: `verified` = minimal-profile slug, probe-covered (S4); `unverified` = non-minimal richer slug, opt-in — no probe/checker evidence yet, treat as starting point until probed. Exactly one row per distinct slug; `scripts/check-model-routing.sh` enforces coverage + status values.

| Model slug | Status |
|---|---|
| `opencode-go/deepseek-v4.1-flash` | verified |
| `opencode-go/glm-5.3-flash` | unverified |
| `opencode-go/kimi-k3.2-flash` | unverified |
| `opencode-go/muse-ember-1.1` | unverified |
| `nvidia/minimaxai/minimax-m3.1-flash` | unverified |
| `nvidia/moonshotai/kimi-k3.1-pro` | unverified |
| `nvidia/stepfun-ai/step-5-preview` | unverified |
| `nvidia/z-ai/glm-5.3-flash` | unverified |

## Lane resolution

Task-class decides lane; lane file decides agent and model. Pass `--task-class` on every dispatch (code defaults `unknown`; not enforced without it):
`task-class` -> `lane` -> `opencode/models/<lane>.json` (`agent` + `model` + optional `variant`) -> fallback chain.

- Map:
  - `build|fix|config|vendor|docs|ci|platform` -> `build`
  - `design` -> `designer` (exclusive: `designer`/`designer-fallback` lane only; other lanes reject class, designer lane rejects other classes)
  - `test` -> `tester` (exclusive: `tester`/`tester-fallback` lane only; build no longer accepts `test`)
  - `research` -> `audits`
  - `review` -> `review`
  - `architecture|planning` -> try `build` / `decisions` first; escalate to `architect` / `planning` only with `--flagship-reason "<named build blocker>"`
  - `unknown` -> cheapest fit, default `build`
- Designer and tester: editing roles — designer writes only design blueprints/tokens/mockup notes under repo designer paths, zero code/HTML; tester only role creates/edits/deletes tests, test config, fixtures, snapshots. Both gated by committed `.opencode-scope.json` (designer/tester PRs fail closed without it) and `- Role:` PR footer line. Pipeline: build -> tester -> review -> merge.
- Preflight every dispatch with `scripts/dispatch-guard.sh`.
- **Architect** always requires `--architect-reason/--flagship-reason` naming blocker normal build cannot solve (regardless which model it resolves to). Any resolved model containing `gemini-4-argon` on any lane also requires same reason. Never architect for build fixes, review fixes, config, vendoring, docs, CI, tests, migrations, research, or "this feels important" — supplied reason never launders routine work into flagship run.
- **Planning** defaults to `opencode-go/kimi-k3.2-flash` (max), needs no reason flag. If resolves to `gemini-4-argon`, gemini reason guard applies.
- **Remote transport**: `build`/`build-fallback` plus read-only `audits`/`architect` (`plan` agent, never push); `review`/`planning`/`decisions`/`designer`/`tester`/`seo`/`smoke` stay local. Push/PR mechanics and dispatch rule: `.agents/tools/REMOTE_RUNNER.md` §Dispatch rule. Remote never merges, tags, or targets `production`; `scripts/dispatch-guard.sh` + `scripts/remote-opencode-exec.sh` enforce fail-closed.
- **Concurrency caps** (audit-p0 B3 / IDEA-069, `DECISIONS/ADR-009-zero-worktree-queued-execution.md` amendment): local executors up to `LOCAL_MAX_EXECUTORS` (`SABO_LOCAL_WORKERS` env wins, default 1 = ADR-009 serial; pump singleton, per-repo serial, zero worktrees unchanged); remote sessions up to `OPENCODE_RUNNER_MAX_CONCURRENT` (unset = uncapped; over-cap refuses, never queues — `.agents/tools/REMOTE_RUNNER.md` §Remote concurrency cap).

## Effort notation

- opencode: `--variant high` default rung effort. NVIDIA MiniMax-M3.1-Flash uses `--variant thinking` in opencode (provider exposes only `none` and `thinking`; `high` rejected).
- dsh accepted effort values: `low`, `medium`, `high`, `xhigh`, `max`. NVIDIA MiniMax-M3.1-Flash in dsh uses `high` (rejects `thinking`).
- Never write `null` as reasoning effort. Never put `#variant` in model string.

## Fallbacks are manual and orchestrated

- dsh does not switch models inside session; restart with `scripts/dsh-orchestrator.sh --fallback`, then queue.
- opencode has no cross-model fallback; orchestrator re-dispatches next lane file manually.
- Do not auto-retry after side effects. Classify failure first; then re-dispatch or queue.
- Terminal fallback always queue-on-exhaustion.

## Quota telemetry

- `scripts/quota-meter.sh` reads `https://opencode.ai/zen/go/v1/usage` using `~/.local/share/opencode/auth.json` (or `OPENCODE_GO_API_KEY`).
- Rolling windows: 5-hour, weekly, monthly. Warn at 80% (exit 2), critical at 95% (exit 3).
- Default endpoints subscription/free only (OpenCode Go Plus, free OpenCode Zen, NVIDIA NIM free); never pay-as-you-go unless owner explicitly enables here.
- Snapshot cache: `scripts/quota-meter.sh --snapshot <path>` writes `${QUOTA_SNAPSHOT_FILE:-${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}/quota-snapshot.tsv}` (atomic TSV). Refresh when stale (default max age 3600s, `QUOTA_SNAPSHOT_MAX_AGE_SEC`).
- `dispatch-guard.sh` reads the snapshot only (never fetches): warn 80 (`QUOTA_WARN`) = flagship demote-or-fail / standard warn; crit 95 (`QUOTA_CRIT`) = nvidia-only; stale/missing = fail-closed flagship, warn standard. Refusals append `quota-switch.tsv` beside the snapshot.
- Token scope: `scripts/token-scope-check.sh --snapshot <path>` (run by `doctor.sh --network`) caches `${TOKEN_SCOPE_SNAPSHOT_FILE:-${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}/token-scope.tsv}` (atomic TSV); exit 0 PASS/WARN, 1 FAIL, 4 no-write (transport/no token, prior snapshot preserved).
- Minimum classic set is `{repo}` (+`workflow` only for `.github/workflows` pushes); `admin*`/`*org*`/`delete_repo` scopes FAIL; fine-grained/App tokens (no `X-OAuth-Scopes` header) WARN unverifiable.
- `dispatch-guard.sh` reads the token snapshot only (never calls network/writer): fresh FAIL hard-fails every lane (`dispatch-guard: FAIL: token-scope `, exit 64, queue-pump parks); stale (default `TOKEN_SCOPE_MAX_AGE_SEC=86400`)/missing/malformed/WARN = warn-only, all lanes pass, no switch-log write.
