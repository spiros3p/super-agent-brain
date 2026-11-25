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

> **Customizing harnesses and models**: edit `dsh/models/*.yml` and `opencode/models/*.json` (or ask your setup agent during `SETUP.md` Phase 2), then run `scripts/check-model-routing.sh` to verify provider rules and reviewer-builder family diversity.

## Default routing table (v7 baseline)

| Role / Lane | Seat & agent | Default (`<lane>.json`) | Fallback 1 (`<lane>-fallback.json`) | Fallback 2 (`<lane>-fallback-2.json`) |
|---|---|---|---|---|
| Orchestrator loop | `dsh` | `opencode-go/deepseek-v4.1-flash` high | `nvidia/minimaxai/minimax-m3.1-flash` high | queue |
| Build (`build`) | `opencode` `build` | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` high | `nvidia/minimaxai/minimax-m3.1-flash` high |
| Review (`review`) | `opencode` `plan` | `opencode-go/claude-haiku-5-5` high | `opencode/deepseek-v4.1-flash-free` high | `nvidia/stepfun-ai/step-5-preview` high |
| Audits (`audits`) | `opencode` `plan` | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` high | `nvidia/stepfun-ai/step-5-preview` high |
| Decisions (`decisions`) | `opencode` `plan` | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` high | `nvidia/minimaxai/minimax-m3.1-flash` high |
| Architect (`architect`) | `opencode` `build` | `opencode-go/gemini-4-argon` high (needs `--flagship-reason`) | `opencode/deepseek-v4.1-flash-free` high | `nvidia/stepfun-ai/step-5-preview` high |
| Hard planning (`planning`) | `opencode` `plan` | `opencode-go/gemini-4-argon` high (needs `--flagship-reason`) | `opencode-go/deepseek-v4.1-flash` high | `nvidia/minimaxai/minimax-m3.1-flash` high |
| SEO / growth (`seo`) | `opencode` `build` | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` high | `nvidia/minimaxai/minimax-m3.1-flash` high |
| Smoke (`smoke`) | `opencode` `plan` | `opencode/deepseek-v4.1-flash-free` high | - | - |

**Reviewer diversity (`DECISIONS/ADR-005-reviewer-diversity.md`)**: the reviewer must be from a different model family than the builder. Skip any fallback rung that matches the builder's family. The review executor is the read-only `plan` agent: it comments, it never edits.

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
- Smoke then batch: new scope runs `smoke` first, then `--batch`.

## Quota telemetry

- `scripts/quota-meter.sh` reads `https://opencode.ai/zen/go/v1/usage` using `~/.local/share/opencode/auth.json` (or `OPENCODE_GO_API_KEY`).
- Rolling windows: 5-hour, weekly, monthly. Warn at 80% (exit 2), critical at 95% (exit 3).
