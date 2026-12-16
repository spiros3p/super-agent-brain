# OPS PACK - Website forks: backups, quotas, updates, rollback, incidents

Answer first: every fork gets backup schedules + restore drills, quota watches, a pinned update cadence, per-layer rollback steps, and incident first steps. Production changes stay owner-gated. No secrets in the repo.

Source: `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`.

## 1. Backups and restore drills

| Layer | What | Schedule | Destination | Drill |
|---|---|---|---|---|
| Site source/content | Git repo + Pages deploys | continuous (git) + Pages history | GitHub | clone build on clean dir; deploy rollback check |
| Sveltia Additions | Durable Object state (auth/config) | per-tenant DO export [FILL: cadence] OR recorded accepted-loss decision | owner storage/R2 | restore into staging tenant at intake |
| Postgres (Supabase/Neon/Strapi) | logical dump | nightly `pg_dump` | R2 bucket (`eu` jurisdiction) | restore to scratch DB weekly (check U5) |
| Media | R2 bucket | versioned copies per policy | R2 (`eu` jurisdiction) | sample restore at intake |
| Umami analytics | Postgres dump | [FILL: cadence] | owner server/R2 | tested restore at intake |
| Secrets/config | secret store export (owner-only) | on change | owner password manager | inventory check, no values in repo |

Rules:
- Restore drill is proven, not assumed: restore to scratch, compare row/file counts, record date + evidence link on the fork ticket.
- Owner of each backup destination is recorded in the fork handover checklist.
- Additions backup: either per-tenant DO export or an explicit accepted-loss decision; no silent gap.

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

- Quota telemetry: extend `scripts/quota-meter.sh` / U8 reporting for the fork's provider set; watch report goes to orchestrator, anomalies open tickets.
- Known cost triggers are enumerated in the demand spec and handover checklist.

## 3. Update cadence and auto-merge-deps

- Pin CMS packages: `@sveltia/cms ^5`, `@sveltia/cms-additions` pinned exact version; pin Umami version; pin Strapi image tag (fallback).
- Dependency updates land via PR on `dev`:
  - patch/minor dev-dependency and lockfile updates with green CI + review may auto-merge to `dev` using the `auto-merge-deps` pattern (owner enables per fork; never on `production`).
  - Sveltia CMS/Additions, auth, build toolchain major updates: owner review + preview check.
- Owner-gated prod changes only: any PR to `production` is owner-merged; agent never merges/deploys production. Agents may hold prod read-only scoped creds for validation.
- Fork template version freeze for v1: upgrade template explicitly via fork ADR-lite + owner decision.

## 4. Rollback per layer

| Layer | Rollback |
|---|---|
| Static site (Pages) | redeploy previous successful deployment (RB-002); revert merge commit on `dev` |
| Worker (form intake/headers) | deploy previous Worker version from Cloudflare dashboard/CLI history (owner-gated prod) |
| CMS content | revert content commit in repo (Sveltia commits to git); Strapi: restore DB/media (RB-006) |
| Database | restore latest dump to scratch then cut over (owner-gated); never hand-edit prod rows |
| DNS / routes | revert DNS change in owner account; record before/after |
| Analytics | restore Umami dump; forwarder outage = gap noted, not data loss of site |
| Secrets | rotate in owner account; update consumers; record rotation date |

Every rollback is recorded in `RISK-LOG.md` with the triggering ticket.

## 5. Incident first steps

1. **Stop the bleeding**: no new deploys; identify layer + blast radius (site down, form mail broken, data leak, spam, quota hit).
2. **Protect data**: do not mutate prod to debug; capture logs/screenshots/error ids; check for PII/secrets before sharing.
3. **Communicate**: notify owner via the configured outbound channel; one incident ticket; no prod changes without owner approval.
4. **Rollback or mitigate** using the layer table above (runbooks RB-001..RB-006).
5. **Preserve evidence**: logs, commit SHA, deploy id, time window; redact secrets.
6. **Record**: `RISK-LOG.md` line + post-incident ticket; add a check or test if recurrence is possible.
7. **Revisit triggers**: EU gap register, quota watch, backup drill if the incident exposes a gap.

## 6. Production access custody

- Owner holds prod gates: merge/deploy approval, secret creation/custody/rotation, prod account admin.
- Agent prod read-only credentials: orchestrator-only custody, stored separately from executor-accessible files; inventory records scope + rotation date.
- Build, designer, and tester get zero production credentials; dev/staging/preview only.
- Resend keys are domain-scoped sending keys; Resend is excluded from agent read-only credentials (no read-only key exists).

## 7. Fork lifecycle hooks

- Stage start gates and approval evidence: `.agents/skills/project-lifecycle/SKILL.md`.
- Fork init registers repo in `scripts/workspace.conf` + `.gitignore`, stamps template commit SHA, scaffolds current stage only.
- Fork checks offered at SETUP, all disabled by default: `U1`, `U5`, `U6`, `U8`, `U12`, `U13`.
