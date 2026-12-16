# RB-006 - Strapi fleet (CMS fallback) deploy / restore / upgrade

**Status: SKELETON - fill hostnames, sizes, and secrets paths at first Strapi fork. Validate by hand before use.**

- **Trigger**: Sveltia CMS + Additions binding conditions fail for a fork (e.g. no-2FA/SSO acceptance refused, pilot gate fails, contracted handover demands self-hosted CMS, media/editor limits block), or owner chooses Strapi as the fallback.
- **Preconditions**: owner-approved demand spec + stage roadmap note the CMS fallback decision (fork ADR-lite). One container + one database per client on an EU VPS. No shared multi-tenant database. Secrets live in the owner-managed env/secret store, never in the repo.
- **Topology**:
  - per client: `<client>-strapi` container + `<client>-db` (Postgres) + reverse proxy route + object storage for media (R2 bucket, `eu` jurisdiction preferred).
  - EU VPS location recorded in the fork EU gap register; data categories and processor notes updated.
- **Steps (provision)**:
  1. Confirm decision + stage ticket approval evidence.
  2. Create per-client DB and role; generate strong credentials into the secret store (never print).
  3. Pin the Strapi image tag and plugin versions ([FILL: pinned versions]).
  4. Start container with env file path `[FILL: env path]`; mount media volume or R2 credentials.
  5. Configure admin account (pen-name accounts for editors; MFA per owner acceptance), content types per blueprint (`templates/blueprint.md`).
  6. Put the site behind the reverse proxy with TLS; block public admin except allowlist/VPN per owner.
  7. Schedule nightly DB dump + media sync to R2; record backup destination and owner.
  8. Add quota/health checks and log rotation.
- **Verification**: admin login works; content types match blueprint; create/edit/publish a test entry -> site build hook fires -> preview shows change; nightly backup file exists; restore drill (below) passes.
- **Restore drill**:
  1. Stop writes or use a scratch DB.
  2. Restore latest dump into scratch DB; point a throwaway Strapi container at it.
  3. Verify entry counts, media links, admin access; record date + evidence path in fork ticket.
- **Upgrade**:
  1. Pin versions in repo/compose; upgrade on a copy DB first.
  2. Run restore drill + smoke e2e on preview.
  3. Prod upgrade is owner-gated (owner merges/deploys); record rollback image tag.
- **Rollback**: redeploy previous pinned image tag + previous DB dump if migration is incompatible. Restore media from R2 snapshot. Record in `RISK-LOG.md`.
- **Handover**: admin owner transferred per checklist (client-owned recommended); env/secret paths documented without values; runbook + gap register + backups list delivered.
- **Limits**: never run shared Strapi for multiple clients; never store secrets in git; never upgrade prod without owner approval; do not run without a tested backup.
