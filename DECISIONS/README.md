# DECISIONS - Architecture Decision Records

> One file per locked architectural decision. Status is one of: `accepted` / `superseded` / `challenged` / `proposed` (proposed/spike docs are not locked decisions and authorize no implementation). The orchestrator cites ADRs in briefs when the "why" matters.

| ADR | Title | Status |
|---|---|---|
| ADR-001 | Brain in markdown, swappable harness seats | accepted |
| ADR-002 | Hybrid harness: orchestrator seat + isolated executor seat | accepted |
| ADR-003 | Predictable cost & lane-based model escalation | accepted |
| ADR-004 | Check catalog: all disabled by default, human-enabled via PR | accepted |
| ADR-005 | Reviewer model must be from a different model family than builder | accepted |
| ADR-006 | Authority model: L2-dev deploys, owner-only production | accepted |
| ADR-007 | One-way outbound notifications and local ticket ledger | accepted |
| ADR-008 | Preemptive red-CI auto-fix on dev (bounded to 2 attempts) | accepted |
| ADR-009 | Zero worktrees, queued per-repo execution in main checkouts | accepted |
| ADR-010 | Website product line: stack defaults, zero-cost runway, EU posture, gap register | accepted |
| ADR-011 | Website delivery roles, scope enforcement, lifecycle, and governance | accepted |
| ADR-012 | License: keep MITNC-1.0 for v0.1.0, revisit before public/hosted launch | superseded |
| ADR-013 | dsh-superagent lineage: derived prototype, local brain, ports are copies | accepted |
| ADR-014 | License: AGPL-3.0-only community + commercial by separate agreement | accepted |
| ADR-015 | Local-only execution: remote deletion, uncapped per-repo parallelism, persistent per-ticket sessions | accepted |
| ADR-016 | Merge-evidence verdicts: unverified rows, evidence class, latest-row revocation (+ 8a C5/E7 amendment) | accepted (amended) |
| ADR-017 | Approval protocol: head-bound phrase, comment-key consumption ledger, replay refusal | superseded (step 8a) |
| ADR-019 | Executor isolation: hostile-agent-resistant evidence (option A implemented sonnet-audit-2) | superseded (v1 step 8b) |
