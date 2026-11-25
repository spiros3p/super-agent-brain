# CHECKS.md - Upkeep & proactive check catalog

> **Every check ships DISABLED by default.** The human enables checks (and sets cadence) during `SETUP.md` or any time after. The orchestrator may propose new checks, retire stale ones, and tune budgets — always as a PR to this file that the human merges.

## Lifecycle rules

- A check runs only if `status = enabled` AND its cadence condition is met.
- **Cadence semantics**: on an always-on VPS, cadences are real cron times. On a local workstation, "weekly" means "runs when the workspace is open AND 7+ days since last run".
- Budgets are checked BEFORE launch — a check over budget waits for the next digest.
- Failure policy: one retry (passing infra failures only), then park, then digest.
- Cooldown: the same finding may not be re-proposed within 4 weeks unless its signal moved more than 10%.
- Every run appends an evidence link (log or report path) to the row.

## Upkeep (defensive - keep the platform healthy; eligible to act at L2+)

| ID | Name | What it does | Suggested cadence | Budget | Status | Last run / evidence |
|---|---|---|---|---|---|---|
| U1 | Infra hygiene sweep | TLS expiry, disk, DB health/bloat, cache memory, backup freshness, container status. Zero-token script; anomalies become triggers. | daily | ~0 tokens | disabled | - |
| U2 | Error triage | New error-tracker issues + uptime anomalies + failed runs since last pass: known issues auto-closed, new ones filed and queued. | daily | flash, ~$0.05 | disabled | - |
| U3 | Content / data consistency | Stuck drafts, broken relations, orphan media, data invariants. | daily | flash, ~$0.10 | disabled | - |
| U4 | Deps & security queue | Triage dependency PRs; package audit / OSV criticals. Weekly deep batch on Mondays. | daily + Mon deep | 3 agent-runs | disabled | - |
| U5 | Backup mini restore drill | Restore latest backup to scratch DB, compare row counts vs prod. Fail = incident. | weekly (Sat) | ~0 tokens | disabled | - |
| U6 | SEO technical health | GSC crawl errors, sitemap, robots, canonicals, meta, Core Web Vitals, dead links. | weekly (Mon) | ~$0.50 | disabled | - |
| U7 | Docs & brain sync | Runbooks / AGENTS.md / skills vs actual code drift. | weekly (Fri) | ~$0.30 | disabled | - |
| U8 | Quota & cost metering report | Live quota windows via `scripts/quota-meter.sh` (5h/week/month, 80%/95%), usage projections. | daily | ~0 tokens | disabled | - |
| U9 | Certificates & DNS | Expiry dates, CDN/DNS config drift vs brain docs. | monthly (1st) | ~0 tokens | disabled | - |
| U10 | Lane/model dispatch audit | Scan `.opencode-exec/dispatch-log.tsv` with `scripts/audit-lane-dispatch.sh` (zero-token awk): flagship/architect without a reason; architect task_class outside architecture/planning/unknown; >2 flagship dispatches in 24h. | weekly | ~0 tokens | disabled | - |
| U11 | Review provenance audit | Zero-token check: PR `## Agents & models` footer reviewer vs builder (reviewer differs from builder family) plus `dispatch-log.tsv` shows a `review` lane with `--task-class review` per reviewed PR. | weekly | ~0 tokens | disabled | - |
| U12 | Red CI auto-fix watch | Watch latest dev deploy/CI runs across dev-capable repos. Red run caused by our merge: auto-dispatch build fix, review, merge, redeploy (max 2 attempts per signature). | every 2h | ~0 tokens | disabled | - |
| U13 | Per-repo queue pump | Drain `.opencode-exec/repo-queue.tsv` via `scripts/queue-pump.sh` in review-first order with singleton lock and 500MB memory floor. | every 2h | ~0 tokens | disabled | - |

## Proactive (offensive - improve the platform; proposals only, never direct prod changes)

| ID | Name | What it does | Suggested cadence | Budget | Status | Last run / evidence |
|---|---|---|---|---|---|---|
| P1 | SEO opportunity scan | Query mining (high impressions, low CTR), content gaps. Proposals only. | weekly (Sun) | ~$1 | disabled | - |
| P2 | Test debt attack | One weakest module per run: coverage + regression tests as PRs (max 2 PRs). | weekly (Tue) | ~$0.50 | disabled | - |
| P3 | Tech-debt groom | TODO/FIXME census, refactor candidates, dependency majors plan. | biweekly (Wed) | ~$0.30 | disabled | - |
| P4 | Performance budgets | Bundle size trends, Lighthouse deltas, asset audit. Max 1 PR. | biweekly (Thu) | ~$0.30 | disabled | - |
| P5 | Business KPI digest | Core funnel conversions, retention/churn, growth metrics from `BUSINESS.md`. | weekly (Sun) | flash | disabled | - |
| P6 | Ecosystem watch | Framework / runtime / harness releases, breaking changes, security advisories. | weekly (Sun) | ~$0.30 | disabled | - |
| P7 | Incident follow-up audit | Postmortem action items done? Repeated incidents? | monthly (1st) | ~0 tokens | disabled | - |
| P8 | Content / growth pipeline | Ranked feature or content ideas; drafts as PRs only after approval. | weekly (Sun) | ~$0.50 | disabled | - |

## Digests (fixed, always on once any check is enabled)

- **Daily digest** (09:00 local timezone): what ran, what parked, quota snapshot, today's plan.
- **Weekly report** (Monday 09:00 local timezone): wins, incidents, usage, suggestions.
- **Monthly first**: restore drill, cost analysis, autonomy-ladder evidence review.
