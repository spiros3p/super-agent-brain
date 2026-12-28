# OPS PACK - Website forks: backups, quotas, updates, rollback, incidents

Answer first: every fork gets backup schedules + restore drills, quota watches, pinned update cadence, per-layer rollback steps, incident first steps. Keep production changes owner-gated. No secrets in repo.

Source: `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`.

## 1. Backups and restore drills

| Layer | What | Schedule | Destination | Drill |
|---|---|---|---|---|
| Site source/content | Git repo + Pages deploys | continuous (git) + Pages history | GitHub | clone build on clean dir; deploy rollback check |
| Sveltia Additions | Durable Object state (auth/config) | per-tenant DO export (populate during SETUP.md: cadence) OR recorded accepted-loss decision | owner storage/R2 | restore into staging tenant at intake |
| Postgres (Supabase/Neon/Strapi) | logical dump | nightly `pg_dump` | R2 bucket (`eu` jurisdiction) | restore to scratch DB weekly (check U5) |
| Media | R2 bucket | versioned copies per policy | R2 (`eu` jurisdiction) | sample restore at intake |
| Umami analytics | Postgres dump | (populate during SETUP.md: cadence) | owner server/R2 | tested restore at intake |
| Secrets/config | secret store export (owner-only) | on change | owner password manager | inventory check, no values in repo |

Rules:
- Prove restore drill, not assume: restore to scratch, compare row/file counts, record date + evidence link on fork ticket.
- Record owner of each backup destination in fork handover checklist.
- Back up Additions: per-tenant DO export or explicit accepted-loss decision; no silent gap.

## 2. Quota watches

| Quota | Cap | Trigger / action |
|---|---|---|
| Cloudflare Pages builds | 500/mo per **account** (previews included) | count builds; constrain preview builds (skip_ci/manual deploy hook or trimmed previews); watch at 70% |
| Sveltia Additions on Workers Free | 5 GB DO storage, 100k req/day account-wide (free) | watch at 70%; staging tenant before Worker upgrade; Worker paid limits $5/mo trigger if exceeded |
| Neon Free | 20 GB account cap (~20-client ceiling) | watch storage; flip client to paid per-client or Supabase Pro before ceiling |
| Resend | Free: 3 domains ($0 clients 1-3); Pro $20/mo clients 4-10 (10 domains + add-on); $40/mo clients 11+ | watch domain count + volume; 4th domain = paid trigger |
| Turnstile | 20 widgets account cap | hard trigger at client 21: hostname pooling default escalation; Enterprise only if contract demands |
| Workers paid | $5/mo | paid trigger when free limits hit |
| GitHub rulesets | free on public; paid on private | paid trigger recorded before enabling |
| Supabase Pro | ~$25/mo (`eu-central-1`) | paid target when a stage needs data/auth |

- Extend `scripts/quota-meter.sh` / U8 reporting for fork provider set; send watch report to orchestrator, open tickets for anomalies.
- Enumerate known cost triggers in demand spec + handover checklist.

## 3. Update cadence and auto-merge-deps

- Pin CMS packages: `@sveltia/cms ^5`, `@sveltia/cms-additions` exact pin; pin Umami version; pin Strapi image tag (fallback).
- Dependency updates land via PR on `dev`:
  - Auto-merge patch/minor dev-dependency + lockfile updates to `dev` with green CI + review using `auto-merge-deps` pattern (owner enables per fork; never on `production`).
  - Require owner review + preview check for major Sveltia CMS/Additions, auth, build toolchain updates.
- Keep prod changes owner-gated only: owner merges any PR to `production`; never let agent merge/deploy production. Allow agents prod read-only scoped creds for validation.
- Freeze fork template version for v1: upgrade template explicitly via fork ADR-lite + owner decision.

## 4. Rollback per layer

| Layer | Rollback |
|---|---|
| Static site (Pages) | redeploy previous successful deployment (`RUNBOOKS.md` §RB-002); revert merge commit on `dev` |
| Worker (form intake/headers) | deploy previous Worker version from Cloudflare dashboard/CLI history (owner-gated prod) |
| CMS content | revert content commit in repo (Sveltia commits to git); Strapi: restore DB/media (`RUNBOOKS.md` §RB-006) |
| Database | restore latest dump to scratch then cut over (owner-gated); never hand-edit prod rows |
| DNS / routes | revert DNS change in owner account; record before/after |
| Analytics | restore Umami dump; forwarder outage = gap noted, not data loss of site |
| Secrets | rotate in owner account; update consumers; record rotation date |

Record every rollback in `RISK-LOG.md` with triggering ticket.

## 5. Incident first steps

1. **Stop the bleeding**: deploy nothing new; identify layer + blast radius (site down, form mail broken, data leak, spam, quota hit).
2. **Protect data**: never mutate prod to debug; capture logs/screenshots/error ids; check PII/secrets before sharing.
3. **Communicate**: notify owner via configured outbound channel; open one incident ticket; make no prod changes without owner approval.
4. **Rollback or mitigate** using layer table above (`RUNBOOKS.md` RB-001..RB-006).
5. **Preserve evidence**: logs, commit SHA, deploy id, time window; redact secrets.
6. **Record**: add `RISK-LOG.md` line + post-incident ticket; add check/test if recurrence possible.
7. **Revisit triggers**: check EU gap register, quota watch, backup drill if incident exposes gap.

## 6. Production access custody

- Owner holds prod gates: merge/deploy approval, secret creation/custody/rotation, prod account admin.
- Keep agent prod read-only credentials orchestrator-only, stored separately from executor-accessible files; record scope + rotation date in inventory.
- Give build, designer, tester zero production credentials; dev/staging/preview only.
- Treat Resend keys as domain-scoped sending keys; exclude Resend from agent read-only credentials (no read-only key exists).

## 7. Fork lifecycle hooks

- Follow stage start gates + approval evidence: `.agents/skills/project-lifecycle/SKILL.md`.
- Register repo at fork init in `scripts/workspace.conf` + `.gitignore`, stamp template commit SHA, scaffold current stage only.
- Offer fork checks at SETUP, all disabled by default: `U1`, `U5`, `U6`, `U8`, `U12`, `U13`.
