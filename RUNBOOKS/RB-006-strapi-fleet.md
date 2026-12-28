# RB-006 - Strapi fleet (CMS fallback) deploy / restore / upgrade

**Status: SKELETON - fill hostnames, sizes, secrets paths at first Strapi fork. Validate by hand before use.**

- **Trigger**: Sveltia CMS + Additions binding conditions fail for fork (e.g. no-2FA/SSO acceptance refused, pilot gate fails, contracted handover demands self-hosted CMS, media/editor limits block), or owner chooses Strapi fallback.
- **Preconditions**: owner-approved demand spec + stage roadmap note CMS fallback decision (fork ADR-lite). One container + one database per client on EU VPS. No shared multi-tenant database. Secrets live in owner-managed env/secret store, never in repo.
- **Topology**:
  - per client: `<client>-strapi` container + `<client>-db` (Postgres) + reverse proxy route + object storage for media (R2 bucket, `eu` jurisdiction preferred).
  - EU VPS location recorded in fork EU gap register; update data categories and processor notes.
- **Steps (provision)**:
  1. Confirm decision + stage ticket approval evidence.
  2. Create per-client DB and role; generate strong credentials into secret store (never print).
  3. Pin Strapi image tag and plugin versions (populate during SETUP.md: pinned versions).
  4. Start container with env file path `(populate during SETUP.md: env path)`; mount media volume or R2 credentials.
  5. Configure admin account (pen-name accounts for editors; MFA per owner acceptance), content types per blueprint (`templates/blueprint.md`).
  6. Put site behind reverse proxy with TLS; block public admin except allowlist/VPN per owner.
  7. Schedule nightly DB dump + media sync to R2; record backup destination and owner.
  8. Add quota/health checks and log rotation.
- **Verification**: admin login works; content types match blueprint; create/edit/publish test entry -> site build hook fires -> preview shows change; nightly backup file exists; restore drill (below) passes.
- **Restore drill**:
  1. Stop writes or use scratch DB.
  2. Restore latest dump into scratch DB; point throwaway Strapi container at it.
  3. Verify entry counts, media links, admin access; record date + evidence path in fork ticket.
- **Upgrade**:
  1. Pin versions in repo/compose; upgrade on copy DB first.
  2. Run restore drill + smoke e2e on preview.
  3. Prod upgrade owner-gated (owner merges/deploys); record rollback image tag.
- **Rollback**: redeploy previous pinned image tag + previous DB dump if migration incompatible. Restore media from R2 snapshot. Record in `RISK-LOG.md`.
- **Handover**: transfer admin owner per checklist (client-owned recommended); document env/secret paths without values; deliver runbook + gap register + backups list.
- **Limits**: never run shared Strapi for multiple clients; never store secrets in git; never upgrade prod without owner approval; do not run without tested backup.
