# ROUTING.md - Harness seats, model routing, fallbacks, quotas

> **Default rule: predictable cost, zero surprise API spend.** Our default template uses OpenCode Go Plus, free OpenCode Zen, and free NVIDIA NIM endpoints. During `SETUP.md`, you can keep these defaults or customize your harnesses, providers, and per-lane models.

## Seats (Harnesses)

- **Orchestrator seat (default: `dsh`)** - web/tui session at the platform root, started with `scripts/dsh-orchestrator.sh` (applies `dsh/models/orchestrator.yml`).
  - Default loop model: `opencode-go/deepseek-v4.1-flash` (`reasoningEffort: high`).
  - Fallback loop model: `nvidia/minimaxai/minimax-m3.1-flash` (`reasoningEffort: high`) via `scripts/dsh-orchestrator.sh --fallback`; then queue.
  - Headless read-only digest: `dsh --profile headless` via `dsh/models/digest.yml`.
- **Executor seat (default: `opencode`)** - invoked via `scripts/opencode-exec.sh`. Each routing rung is a JSON lane file in `opencode/models/<lane>.json`.
  - Build lanes use the built-in `build` agent (file edits + bash enabled).
  - Review, planning, decision, and audit lanes use the built-in `plan` agent (edit and bash denied).

> **Customizing harnesses and models**: edit `dsh/models/*.yml` and `opencode/models/*.json` (or ask your setup agent during `SETUP.md` Phase 2), then run `scripts/check-model-routing.sh` to verify provider rules, reviewer-builder family diversity, and that this table matches the lane files.

## Routing table

| Role | Seat / agent | Default | Fallback 1 | Fallback 2 / terminal |
|---|---|---|---|---|
| Orchestrator loop | dsh | `opencode-go/deepseek-v4.1-flash` high | `nvidia/minimaxai/minimax-m3.1-flash` high | queue |
| Hard planning | opencode `plan` | `opencode-go/minimax-m4` high | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
| Structured decisions | opencode `plan` | `opencode-go/step-5` high | `nvidia/minimaxai/minimax-m3.1-flash` thinking | queue |
| Audits | opencode `plan` | `opencode-go/muse-ember-1.1-free` high | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
| Build | opencode `build` | `opencode-go/muse-ember-1.1-free` high | `nvidia/stepfun-ai/step-5-preview` high | queue |
| Architect | opencode `build` | `opencode-go/minimax-m4` high | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |
| Review | opencode `plan` | `opencode-go/claude-haiku-5-5` high | `nvidia/minimaxai/minimax-m3.1-flash` thinking | queue |
| SEO / business | opencode `build` | `opencode-go/deepseek-v4.1-flash` high | `nvidia/moonshotai/kimi-k3.1-pro` high | queue |

**Smoke lane**: `opencode/models/smoke.json` is a zero-cost free-Zen `plan` lane (`opencode/deepseek-v4.1-flash-free`, high) used by setup/boot checks. New scope runs `smoke` first, then the batch with `--batch`.

**Reviewer diversity (`DECISIONS/ADR-005-reviewer-diversity.md`)**: the reviewer must be from a different model family than the builder. Skip any fallback rung that matches the builder's family. The review executor is the read-only `plan` agent: it comments, it never edits.

**Lane files**: each opencode row maps to `opencode/models/<lane>.json` (default) and `<lane>-fallback.json` (fallback 1). The lane file declares `agent`, `model`, and `variant`. `scripts/check-model-routing.sh` fails if this table and the lane files disagree.

## Lane resolution

Task-class decides the lane; the lane file decides the agent and model:
`task-class` -> `lane` -> `opencode/models/<lane>.json` (`agent` + `model` + optional `variant`) -> fallback chain.

- Map:
  - `build|fix|config|vendor|docs|ci|test|platform` -> `build`
  - `research` -> `audits`
  - `review` -> `review`
  - `architecture|planning` -> try `build` / `decisions` first; escalate to `architect` / `planning` only with `--flagship-reason "<named build blocker>"`
  - `unknown` -> cheapest fit, default `build`
- Preflight every dispatch with `scripts/dispatch-guard.sh`.
- **Architect** always requires `--architect-reason/--flagship-reason` naming the blocker a normal build cannot solve (regardless of which model it resolves to). Any resolved model containing `gemini-4-argon` on any lane also requires the same reason.
- **Planning** defaults to `opencode-go/minimax-m4`, so it needs no reason flag. If it ever resolves to `gemini-4-argon`, the gemini reason guard applies.
- **Remote transport**: `build`/`build-fallback` plus the read-only `audits`/`architect` lanes (`audits`/`audits-fallback`, `architect`/`architect-fallback` run with the `plan` agent; `seo`/`smoke` for setup). Remote `build`/`build-fallback` lanes commit and push `opencode/<ticket>`, then the local wrapper verifies the pushed SHA and opens (or reuses) the dev PR via `scripts/pr-create.sh`. `--no-push` suppresses push+PR. Audits and architect lanes stay read-only and never push. `review`/`planning`/`decisions` stay local. Remote never merges, never tags, never targets `production`.

## Effort notation

- opencode: `--variant high` is the default rung effort. NVIDIA MiniMax-M3.1-Flash uses `--variant thinking` in opencode (the provider exposes only `none` and `thinking`; `high` is rejected).
- dsh accepted effort values: `low`, `medium`, `high`, `xhigh`, `max`. NVIDIA MiniMax-M3.1-Flash in dsh uses `high` (it rejects `thinking`).
- Never write `null` as a reasoning effort. Never put `#variant` in a model string.

## Fallbacks are manual and orchestrated

- dsh does not switch models inside a session; restart with `scripts/dsh-orchestrator.sh --fallback`, then queue.
- opencode has no cross-model fallback; the orchestrator re-dispatches the next lane file manually.
- Do not auto-retry after side effects. Classify the failure first; then re-dispatch or queue.
- Terminal fallback is always queue-on-exhaustion.

## Quota telemetry

- `scripts/quota-meter.sh` reads `https://opencode.ai/zen/go/v1/usage` using `~/.local/share/opencode/auth.json` (or `OPENCODE_GO_API_KEY`).
- Rolling windows: 5-hour, weekly, monthly. Warn at 80% (exit 2), critical at 95% (exit 3).
