# AUTONOMY.md - Autonomy ladder, never-list, kill switch

> Current level: **L2-dev - dev deploys only** (or choose `L1` during `SETUP.md`). This file is the policy version referenced by every ticket Mandate (record the commit hash of this file in each brief). Changes to this file always require a human merge — the orchestrator may propose, never self-edit.

## The ladder

| Level | Name | What the system may do | Status |
|---|---|---|---|
| L0 | Observe | Watch, record, digest. No PRs, no actions. | kill-switch level |
| L1 | Propose | Open PRs for human review. No merges, no prod actions. | default for non-dev repos |
| L2-dev | Dev deploy | Merge feature PRs to `dev` in dev-capable repos after the L2-dev gates. No production, no never-list. | **current** |
| L2 | Auto-merge narrow classes | Auto-merge only: dependencies, tests, docs, copy/UI — and only when ALL L2 gates pass. | locked until gate |
| L3-lite | Runbook remediation | Execute the five registered runbook actions under guards. No other prod actions. | roadmap |

## L2-dev policy (current)

**Scope gate**: `L2-dev` is execution authority, not scope authority. Feature work in live prod apps needs explicit owner scope before a brief is written. On its own initiative, the orchestrator may start **bug fixes only**.

Allowed only in dev-capable repos listed in `DEPLOY.md` and `SERVICES.md`.

Pre-merge gates (ALL must hold before merge):

1. Feature branch `opencode/<ticket>` in the repo main checkout (platform root for brain tickets).
2. PR opened against `dev` and linked to a ticket.
3. Local verification green and PR CI green where the repo has PR CI.
4. One active task in that repo; lock held.
5. No never-list item in the diff.
6. `RISK-LOG.md` line written.
7. Deploy workflow or guard changes require an answered R2 `ACTION` ticket.
8. No open review findings: every `review`-lane finding is fixed in `build` or explicitly waived in the PR by the owner.

Post-merge gates (before claiming done / releasing the lock):

1. Dev deploy green.
2. Dev URL or service flow verified.
3. `REVIEW` ticket recorded/sent.
4. A red dev CI run or failed dev deploy caused by our merged change is auto-fixed (`DECISIONS/ADR-008-red-ci-auto-fix.md`): dispatch a build fix immediately, review, merge, redeploy (max 2 attempts per failure signature).

## Authorization strengths (who can start work)

| Strength | Meaning | Effect |
|---|---|---|
| **explicit** | The authorized human asks, or follows up on a thread with an existing ticket | Work proceeds under this policy |
| **inferred** | A rule/check/bot event matches a written rule | Candidate only: record-only observation or proposal in `ATTENTION.md` |
| **not-admitted** | Anything else (unknown bots, unverified triggers) | Ignored, logged |

## The never-list (no autonomous execution, at any level)

These may appear as agent suggestions, but the system never executes them without an explicit human decision recorded in `DECISIONS/`:

1. Database schema migrations (and any destructive SQL).
2. Infrastructure, DNS, WAF, and CDN configuration changes.
3. Payments, billing, and pricing-tier changes.
4. GDPR/PII operations: exports, deletions, consent changes.
5. Mass sends (newsletter, push, email bursts).
6. Anything violating core business invariants in `BUSINESS.md`.
7. Changes to `AUTONOMY.md` itself.
8. Production merges/deploys (owner-only).
9. Secret creation and workspace/user administration (owner-only).

## Kill switch

The human says `/pause` (or "pause autonomy") — the orchestrator confirms once, drops to `L0`, finishes nothing, opens nothing, and produces a digest of what was in flight. Resume requires an explicit "resume at L[n]".
