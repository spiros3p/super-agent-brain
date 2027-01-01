# RUNBOOKS.md - Numbered, idempotent operational procedures

> Runbook = recipe system may execute (at `L3-lite`) or human may run by hand. Validate every runbook by hand once before it becomes `L3-lite` eligible. Every runbook idempotent. Changes to runbooks arrive via PRs.

Template: every section below contains Trigger / Preconditions / Steps / Verification / Rollback / Limits.

| ID | Runbook | L3-lite eligible | Validated by hand |
|---|---|---|---|
| RB-001 | Service restart | yes (once per incident) | no - validate first |
| RB-002 | Deploy rollback to last green | yes (once) | no - validate first |
| RB-003 | CDN / cache purge (prefix-scoped) | yes | no - validate first |
| RB-004 | Failed job re-run (infra failures only) | yes (once) | no - validate first |
| RB-005 | Disk cleanup | yes (once per day) | no - validate first |
| RB-006 | Strapi fleet (CMS fallback) deploy / restore / upgrade | no - owner-gated | no - skeleton, fill at first Strapi fork |
| RB-007 | Post-merge branch prune | no - owner-gated | no - validate first |
| QUEUE_PUMP_CRON | Per-repo queue pump cron setup (check U13) | n/a | reference |

---

## RB-001 - Service restart

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: 3 consecutive healthcheck failures on service, no deploy in last 2 hours.
- **Preconditions**: service identified by name; no active incident already holding restart budget; not inside deploy window.
- **Steps**:
  1. Confirm trigger conditions from logs (not from memory).
  2. `ssh <server-alias>` then `docker compose restart <service>`
     (populate during SETUP.md: actual compose project path and service names).
  3. Wait 60s; run healthcheck manually.
- **Verification**: healthcheck green twice, 30s apart; Sentry error rate flat 5 minutes.
- **Rollback**: restart has no rollback; if service will not come back up, escalate to human immediately (new incident, not retry).
- **Limits**: once per incident per hour; never restart Postgres (SPOF - see `PLATFORM.md` §Current state and orchestration topology); never chain into RB-002 automatically.

## RB-002 - Deploy rollback to last green

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: Sentry error spike within 2 hours of production deploy.
- **Preconditions**: identify previous green deploy (CI run + image tag); link failing deploy to ticket.
- **Steps**:
  1. Confirm correlation: spike starts after deploy timestamp.
  2. Re-run GitHub Actions production workflow for service with
     previous green ref (populate during SETUP.md: exact workflow dispatch procedure).
  3. Watch healthcheck + error rate for 10 minutes.
- **Verification**: error rate returns to baseline; rolled-back version serves traffic (version endpoint or build hash).
- **Rollback of the rollback**: none - if previous green also fails, declare human incident immediately.
- **Limits**: once per incident; never roll back across schema migration; always open incident file and `ATTENTION.md` entry afterward.

## RB-003 - CDN / Cloudflare cache purge

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: stale content confirmed by checksum (rendered page ≠ deployed build; only cache explains).
- **Preconditions**: identify CDN/Cloudflare zone; know narrow purge scope (prefix or exact URL). Never `purge_everything`, never tag-only purge.
- **Steps**:
  1. Reproduce staleness once: fetch + compare checksum.
  2. Purge via CDN API/dashboard, narrowest scope: prefix purge (scheme-less `host/path`) or exact file URL. Never `purge_everything`.
  3. Re-fetch, compare checksum again.
- **Verification**: checksum matches deployed build.
- **Rollback**: none needed (cache re-warms).
- **Limits**: `purge_everything` forbidden (evicts every site in zone). Prefix/exact-file purges only; max 5 narrow purges/day.

## RB-004 - Failed job re-run

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: job (CI job, cron task, scheduled check) failed exactly once with infra-class error (network, timeout, quota, runner) - not logic error.
- **Preconditions**: failure log classifies infra; job idempotent (re-run cannot double-apply effects); no code changed between failure and re-run.
- **Steps**:
  1. Read failure log; write classification into ticket.
  2. Re-run via job system's native re-run (gh run rerun, scheduler
     re-trigger) (populate during SETUP.md: exact commands).
  3. Watch re-run to completion.
- **Verification**: job green; artifact/output present.
- **Rollback**: none - second infra failure parks job, files incident (logic failures never re-run at all).
- **Limits**: one re-run per job; never re-run jobs mutating external state non-idempotently (payments, sends).

## RB-005 - Disk cleanup

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: disk usage >85% server.
- **Preconditions**: identify largest consumers via `du` before deleting anything; touch nothing outside safe-to-delete list.
- **Steps**:
  1. `df -h` then `du` usual suspects (populate during SETUP.md: paths -
     build caches, old logs, Docker images/containers, tmp dirs).
  2. Delete ONLY from safe list; prune dangling Docker data
     (`docker system prune -f` only if it is on the safe list).
  3. On release, prune legacy `.opencode-exec/` state by age; keep
     `dispatch-log.tsv` as evidence and never prune the secret registry
     (`secrets.tsv`/`secrets.tsv.enc`, `scripts/secret-registry.sh`) — an
     age-pruned registry leaves doctor reporting "no secret registry
     present" while redaction loses its registry. Runner state is
     `.sabo/state.db`.
  4. Re-check usage.
- **Verification**: usage <80%; all services healthy.
- **Rollback**: none (deletions permanent) — why safe list short, explicit, human-approved.
- **Limits**: once/day; if usage rises again within 24h, file incident instead of cleaning again (leak).

## RB-006 - Strapi fleet (CMS fallback) deploy / restore / upgrade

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

## RB-007 - Post-merge branch prune

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: PR merge recorded (merge commit/SHA on the base branch noted on the ticket/PR).
- **Preconditions**: merge recorded for the branch; branch head is an ancestor of the base branch (merged, not merely closed unmerged); branch is not a spared marker.
- **Steps**:
  1. Confirm merged: `git fetch origin`, then
     `git merge-base --is-ancestor origin/<branch> origin/<base>`.
  2. Delete the merged remote branch: `git push origin --delete <branch>`.
  3. Delete the local branch: `git branch -d <branch>`
     (lowercase `-d` only — merged-only guard; never `-D`).
  4. Spare `opencode/caveman-total` (rollback marker) — never delete.
- **Verification**: `git branch -a` shows the branch gone on both sides; base SHA unchanged by the prune.
- **Rollback**: recreate the ref from the merged SHA (`git branch <branch> <sha>`, push the ref back) — commits stay in base history regardless.
- **Limits**: merged branches only, after the merge is recorded; never delete unmerged or closed-without-merge branches under this runbook; one prune pass per merge batch.

## Local dev workflow (super-agent-brain itself)

Answer first: this workflow applies to **this repo only**. Child repos use
runner tasks + owner merges, never this epic/step branch flow.

- **Trigger**: any change to super-agent-brain itself, docs included.
- **Preconditions**: roundtable (builder+DeepSeek+Qwen) held before each
  epic; owner decisions taken via grilling rounds and recorded before
  dispatch.
- **Steps**:
  1. Epic branch `epic/<name>` off `main`.
  2. Step branches `opencode/<ticket>`; PRs target the epic branch, never
     `main` directly.
  3. Each step: DeepSeek standing-reviewer Ship verdict in ponytail-review
     format before merge into the epic branch.
  4. Final whole-epic GLM review before the final `epic/<name>` -> `main` PR.
  5. Final PR left for owner merge/tag/release, unless the owner explicitly
     delegates that merge in chat.
- **Verification**: step Ship verdict recorded on the step PR; whole-epic
  GLM review recorded on the final PR.
- **Rollback**: unmerged step/epic branch — close it, no history rewrite on
  `main`.
- **Limits (ALWAYS)**:
  - No direct commits to `main`; no orchestrator direct production edits —
    docs changes go through branch+PR too.
  - Manual-commit recovery ONLY for wrapper blockers (scanner FP, size
    guard, session death), with orchestrator spot-verify noted in the PR
    body. Any other manual commit is out of workflow.
  - Scope note: child repos are exempt — they use runner tasks + owner
    merges.

## Queue pump cron (U13)

Answer first: when `U13` enabled in `CHECKS.md`, install cron entry below on workspace host (replace `/path/to/super-agent-brain` with workspace root path).

```cron
# runner worker (foreground; container entrypoint auto-starts it):
# /path/to/super-agent-brain/scripts/sabo worker >> /var/log/sabo-worker.log 2>&1
```

Check:

```sh
ls -l /path/to/super-agent-brain/scripts/sabo.py /path/to/super-agent-brain/scripts/sabo
tail -50 /var/log/sabo-worker.log
```
