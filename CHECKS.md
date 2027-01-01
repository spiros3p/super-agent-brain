# CHECKS.md - Upkeep & proactive check catalog

> **Check status lives in the Status column below** (single home; ADR-004 defers here). Ships disabled unless a row says enabled (U13 is the standing exception). Human enables checks (+ sets cadence) in `SETUP.md` or anytime after. Orchestrator may propose new checks, retire stale, tune budgets — always as PR to this file. Human merges.

## Lifecycle rules

- Check runs only if `status = enabled` AND cadence condition met.
- **Cadence semantics**: always-on VPS → real cron times. Local workstation → "weekly" means workspace open AND 7+ days since last run.
- Check budgets BEFORE launch — over-budget check waits next sweep.
- Retry once (passing infra failures only), then park.
- Cooldown: do not re-propose same finding within 4 weeks unless signal moved >10%.
- Append evidence link (log/report path) to row every run.

## Upkeep (defensive - keep the platform healthy; eligible to act at L2+)

| ID | Name | What it does | Suggested cadence | Budget | Status | Last run / evidence |
|---|---|---|---|---|---|---|
| U1 | Infra hygiene sweep | TLS expiry, disk, DB health/bloat, cache memory, backup freshness, container status. Zero-token script; anomalies → triggers. | daily | ~0 tokens | disabled | - |
| U2 | Error triage | New error-tracker issues + uptime anomalies + failed runs since last pass: auto-close known, file + queue new. | daily | flash, ~$0.05 | disabled | - |
| U3 | Content / data consistency | Stuck drafts, broken relations, orphan media, data invariants. | daily | flash, ~$0.10 | disabled | - |
| U4 | Deps & security queue | Triage dependency PRs; package audit / OSV criticals. Weekly deep batch Mon. | daily + Mon deep | 3 agent-runs | disabled | - |
| U5 | Backup mini restore drill | Restore latest backup to scratch DB, compare row counts vs prod. Fail = incident. | weekly (Sat) | ~0 tokens | disabled | - |
| U6 | SEO technical health | GSC crawl errors, sitemap, robots, canonicals, meta, Core Web Vitals, dead links. | weekly (Mon) | ~$0.50 | disabled | - |
| U7 | Docs & brain sync | Runbooks / AGENTS.md / skills vs code drift. | weekly (Fri) | ~$0.30 | disabled | - |
| U8 | Quota & cost metering report | Live quota windows via `scripts/quota-meter.sh` (5h/week/month, 80%/95%), usage projections. | daily | ~0 tokens | disabled | - |
| U9 | Certificates & DNS | Expiry dates, CDN/DNS config drift vs brain docs. | monthly (1st) | ~0 tokens | disabled | - |
| U11 | Review provenance audit | Zero-token check: PR reviewer vs builder model family differs + runner state DB (`sabo log <id>`) shows `review=approved` bound to the pushed head SHA per reviewed PR. | weekly | ~0 tokens | disabled | - |
| U12 | Red CI auto-fix watch | Watch latest dev deploy/CI runs across dev-capable repos. Red run from our merge → auto-dispatch build fix, review, merge, redeploy (max 2 attempts/signature). | every 2h | ~0 tokens | disabled | - |
| U13 | Runner worker | `sabo worker` foreground loop drains `queued` tasks (1 active per repo, parallel across repos, per-repo lock only); check `sabo status` for stuck queued tasks. | on dispatch | ~0 tokens | enabled | - |

## Proactive (offensive - improve the platform; proposals only, never direct prod changes)

| ID | Name | What it does | Suggested cadence | Budget | Status | Last run / evidence |
|---|---|---|---|---|---|---|
| P1 | SEO opportunity scan | Query mining (high impressions, low CTR), content gaps. Proposals only. | weekly (Sun) | ~$1 | disabled | - |
| P2 | Test debt attack | One weakest module/run: coverage + regression tests as PRs (max 2 PRs). | weekly (Tue) | ~$0.50 | disabled | - |
| P3 | Tech-debt groom | TODO/FIXME census, refactor candidates, dependency majors plan. | biweekly (Wed) | ~$0.30 | disabled | - |
| P4 | Performance budgets | Bundle size trends, Lighthouse deltas, asset audit. Max 1 PR. | biweekly (Thu) | ~$0.30 | disabled | - |
| P5 | Business KPI digest | Core funnel conversions, retention/churn, growth metrics from `BUSINESS.md`. | weekly (Sun) | flash | disabled | - |
| P6 | Ecosystem watch | Framework/runtime/harness releases, breaking changes, security advisories. | weekly (Sun) | ~$0.30 | disabled | - |
| P7 | Incident follow-up audit | Postmortem action items done? Repeated incidents? | monthly (1st) | ~0 tokens | disabled | - |
| P8 | Content / growth pipeline | Ranked feature/content ideas; draft PRs only after approval. | weekly (Sun) | ~$0.50 | disabled | - |

## Digests (fixed, always on once any check is enabled)

- **Weekly report** (Mon 09:00 local timezone): wins, incidents, usage, suggestions.
- **Monthly first**: restore drill, cost analysis, autonomy-ladder evidence review.
