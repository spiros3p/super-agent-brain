# PRODUCT.md - What this is, who for, what not

Status: v0.4.0 (current release), self-hosted.

## Positioning

SABO (Super Agent Brain Orchestrating Platform) is a self-hosted workspace that lets one orchestrator agent run governed work across many repos at once: markdown brain holds platform knowledge, deterministic shell scripts guard dispatch/review/merge, swappable harness seats (`dsh` orchestrator, `opencode` executors) do the model work. Clone, run `./scripts/sabo doctor|demo|init`, talk to agent at workspace root. No service to sign up for, no UI to host.

## ICP

Teams running 3-15 repos who want governed multi-repo agents: one coordinated loop over frontend/backend/mobile/CMS/workers/infra, review discipline and audit trail kept, without rewriting platform knowledge into each new model session.

## Non-goals

- No UI. No hosted service. No dashboard, no SaaS control plane.
- No minutes-to-value claim. Setup is interactive (`SETUP.md`); time varies by repos/harnesses. Demo proves loop mechanics offline only.
- No zero-worktree change. Governance kept: main-checkout queued execution, one local executor, one active task per repo (`DECISIONS/ADR-009-zero-worktree-queued-execution.md`).

## Differentiation

- Deterministic shell guardrails over prompt-only setups: `scripts/dispatch-guard.sh` pre-dispatch gate, `scripts/check-model-routing.sh` table/lane parity, `scripts/pr-merge.sh` refuses production base, `scripts/orchestrator-governor.sh` classifies direct actions. Fail closed, exit codes named, tests offline (`scripts/run-tests.sh`).
- Markdown brain over prompt-only setups: knowledge lives in repo files (`AGENTS.md` §Open on demand index), outlives model/harness swap. Routing table is single home; lane files checked against it.
- Cross-family review enforced by checker (`DECISIONS/ADR-005-reviewer-diversity.md`), not by honor system.

## Status

v0.4.0 (current release), self-hosted. License AGPL-3.0-only for current releases, dual-licensed with a commercial license by separate agreement (`LICENSE`, `COMMERCIAL.md`, no pricing published); v0.1.0 release remains under MITNC-1.0 (historical). Model slugs: minimal profile verified, richer defaults unverified/opt-in — see `ROUTING.md` §Verified-minimal profile.
