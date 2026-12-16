# ADR-010 - Website product line: stack defaults, zero-cost runway, EU posture, gap register

**Status**: accepted
**Date**: 2026-12-16
**Related**: ADR-005, ADR-009, ADR-011, `docs/OPS_PACK.md`, `RUNBOOKS/RB-006-strapi-fleet.md`

**Context**: The workspace expands from service repos to a website product line: small client sites built in forked repos. V1 must stay near zero cost for the first 2-3 clients, stay EU-defensible without over-promising, keep one default stack with an explicit fallback, and make every quota/cost/uncertainty a watched fact instead of an assumption.

**Decision**:

1. **Frontend**: Astro default. Next.js fallback. Hugo dropped.
2. **Hosting**: Cloudflare Pages, one project per client. Workers Static Assets is the fallback.
3. **CMS**: Sveltia CMS + Sveltia CMS Additions default, with binding conditions:
   - Pilot gate before client #2: pilot measures builds per editing session (target 1), form mail, restore, and handover.
   - Version pinning: `@sveltia/cms ^5` and `@sveltia/cms-additions` pinned exact version.
   - Branch-protection cost clause: paid GitHub rulesets are a recorded paid trigger.
   - Written no-2FA/SSO acceptance from owner/client (Additions GitHub OAuth has no org 2FA/SSO enforcement).
   - No EU-residency promises: Additions Durable Object jurisdiction is unpinned; store backup is per-tenant DO export or an explicit accepted-loss decision.
   - `omit_empty_optional_fields: true`, media cap + WebP conversion, per-collection SEO fields, pen-name editor accounts.
   - Contracted handover: client CMS access + repo ownership transfer recorded.
   - Editorial workflow default: Publish = one merge = one prod build from the production branch only. Simple workflow only as a recorded preference, with `skip_ci` and a manual/cron deploy hook.
   - Additions is free on Workers Free with account-wide caps (5 GB DO storage, 100k req/day); both are quota watches. Staging tenant before any Worker upgrade.
   - **Fallback**: Strapi fleet - one container + one database per client on an EU VPS (`RUNBOOKS/RB-006-strapi-fleet.md`). Sanity rejected. Shared-table multi-tenancy excluded. WordPress exception decided at fork init (criteria in `templates/handover-checklist.md`; no WP stack built now).
4. **Zero-cost runway (first 2-3 clients)**: v1 has no backend/auth. Zero-cost occupants: Pages free, Sveltia free tiers, Resend Free (3 domains), owner's existing self-hosted Umami instance, R2 free 10 GB. When a stage first needs data: Neon Free per-client in Frankfurt (`aws-eu-central-1`) + Better Auth, gated by a spike before reliance. Steady-state paid target: shared Supabase Pro (~$25/mo, region `eu-central-1`, schema + tables per client, Supabase Auth, nightly `pg_dump` to R2). Neon per-client flip is the fallback; Cognito auth-only is the secondary fallback. Paid triggers: 4th Resend domain, backup/PITR, Workers limits ($5/mo), paid GitHub rulesets. AWS excluded (current Free Plan forbids sensitive data and expires).
5. **Workers**: stateless only - form intake + Turnstile, redirects/locale routing, security headers. Storage role map:
   - R2: media bucket per client (`eu` jurisdiction preferred, free egress).
   - D1: non-critical edge config only.
   - Durable Objects: deliberate coordination only.
   - KV: public config only.
   - Queues: opaque IDs only, never PII payloads.
   - Hyperdrive: Workers -> Postgres.
6. **Turnstile**: 20-widget account cap is a hard trigger at client 21. Hostname pooling is the default escalation; Enterprise only if a contract demands it.
7. **Email (Resend default)**: single operator account; domain-scoped sending keys per client; sending subdomain per client (root mail untouched); tracking + inbound off for form mail; one operator webhook (bounced/failed/complained) routed by `tenant_id` tag; US storage disclosed; fallback Amazon SES `eu-west-1`; domain-claim handover pilot-tested. Cost: $0 clients 1-3, $20/mo clients 4-10, $40/mo clients 11+. Resend is excluded from agent read-only credentials (no read-only key exists).
8. **Analytics**: owner's self-hosted Umami for all forks. Team per client (View-Only login or Share URL credential, or operator-only; recorded), snippet once in the Astro global layout, read-only agent service-user API key, retention/purge routine, tested restore at intake, pinned versions, privacy clause per fork, fallback Plausible CE.
9. **Supabase shared identity table exception**: a shared identity table in one Supabase Pro project is allowed for v1. Per-client schemas/tables + RLS; pilot cross-tenant leak tests; flip to per-client projects (or Neon) on leak-test failure or contract demand. This is the only approved shared-table exception; shared-table multi-tenancy is otherwise excluded.
10. **EU posture**: robust-first with a per-fork gap register (processors, data categories, storage/processing locations, known gaps: Resend US storage, Cloudflare global processing on self-serve, unpinned Sveltia DO, GitHub.com). Revisit triggers recorded. Free preference pins kept: Supabase `eu-central-1`, R2 `eu` jurisdiction, Resend `eu-west-1` sending region.
11. **Quota watches** (`docs/OPS_PACK.md`): Additions 5 GB DO / 100k req/day account-wide; Neon Free 20 GB account cap (~20-client ceiling); Pages 500 builds/mo per account (previews included; constrain preview builds); Resend domains/cost; Turnstile 20 widgets; Workers paid $5/mo; GitHub rulesets; Supabase Pro.
12. **Fork versioning**: forks are frozen at the template commit for v1. Fork init stamps the template SHA in fork decision records. Template upgrades are explicit owner decisions.

**Consequences**: One default stack plus one tested fallback path. Cost stays zero until a stage actually needs data/email volume/limits. EU claims stay accurate via per-fork gap registers. All Sveltia/Resend/Neon/Supabase/Better Auth uncertainties are tracked as fork intake checks rather than assumed.

**Carried uncertainties (fork intake checks)**: Sveltia+Additions pilot gate; Better Auth spike; Resend domain-claim handover; Umami restore at intake; cross-tenant leak tests; CMS restore drill; preview build budget; EU gap register filled; WordPress exception criteria; account ownership decision.
