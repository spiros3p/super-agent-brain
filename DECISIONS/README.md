# DECISIONS - Architecture Decision Records

> One file per locked architectural decision. Status is one of: `accepted` / `superseded` / `challenged` / `proposed` (plus `accepted (amended)` and the ADR-018 tombstone `never issued`; proposed/spike docs are not locked decisions and authorize no implementation). The orchestrator cites ADRs in briefs when the "why" matters.

| ADR | Title | Status |
|---|---|---|
| [ADR-001](ADR-001-brain-over-seats.md) | Brain in markdown, swappable harness seats | accepted |
| [ADR-002](ADR-002-hybrid-harness.md) | Hybrid harness: orchestrator seat + isolated executor seat | accepted |
| [ADR-003](ADR-003-cost-and-lane-escalation.md) | Predictable cost & lane-based model escalation | accepted |
| [ADR-004](ADR-004-check-catalog.md) | Check catalog: status in CHECKS.md, human-enabled via PR | accepted |
| [ADR-005](ADR-005-reviewer-diversity.md) | Reviewer model must be from a different model family than builder | accepted |
| [ADR-006](ADR-006-authority-model.md) | Authority model: L2-dev deploys, owner-only production | accepted |
| [ADR-007](ADR-007-one-way-comms.md) | One-way outbound notifications and local ticket ledger | accepted |
| [ADR-008](ADR-008-red-ci-auto-fix.md) | Preemptive red-CI auto-fix on dev (bounded to 2 attempts) | accepted |
| [ADR-009](ADR-009-zero-worktree-queued-execution.md) | Zero worktrees, queued per-repo execution in main checkouts | accepted |
| [ADR-010](ADR-010-website-product-line.md) | Website product line: stack defaults, zero-cost runway, EU posture, gap register | accepted |
| [ADR-011](ADR-011-website-roles-and-lifecycle.md) | Website delivery roles, scope enforcement, lifecycle, and governance | accepted (amended) |
| [ADR-012](ADR-012-license-mitnc.md) | License: keep MITNC-1.0 for v0.1.0, revisit before public/hosted launch | superseded by ADR-014 |
| [ADR-013](ADR-013-dsh-superagent-lineage.md) | dsh-superagent lineage: derived prototype, local brain, ports are copies | accepted |
| [ADR-014](ADR-014-license-agpl-commercial.md) | License: AGPL-3.0-only community + commercial by separate agreement | accepted |
| [ADR-015](ADR-015-local-only-execution.md) | Local-only execution: remote deletion, uncapped per-repo parallelism, persistent per-ticket sessions | accepted |
| [ADR-016](ADR-016-merge-evidence-verdicts.md) | Merge-evidence verdicts: unverified rows, evidence class, latest-row revocation (+ 8a C5/E7 amendment) | accepted (amended) |
| [ADR-017](ADR-017-approval-protocol.md) | Approval protocol: head-bound phrase, comment-key consumption ledger, replay refusal | superseded (v1 step 8a, 2027-01-01) |
| ADR-018 | Tombstone — number never issued | never issued |
| [ADR-019](ADR-019-executor-isolation.md) | Executor isolation: hostile-agent-resistant evidence (option A implemented sonnet-audit-2) | superseded by v1 posture (step 8b) |
