# Fork handover checklist - <client / site name>

Used at fork init and at every stage approval/handover. Keep current; no secrets in the repo.

## Accounts and ownership

- [ ] Account ownership decided in fork build: client-owned (recommended) | operator-owned (recorded)
- [ ] Domain / DNS custody:
- [ ] GitHub repo owner + collaborators:
- [ ] Cloudflare account owner:
- [ ] CMS editor accounts (pen-name accounts; approved no-2FA/SSO acceptance on file):
- [ ] WP exception decided at fork init: not applicable | recorded decision link (criteria below)

### WordPress exception criteria (fork init only)

WordPress is an exception path, never the default. Approve only when at least one holds and the owner records it in the fork ADR-lite:

- Client/owner mandates WordPress (existing WP content, editors, or plugins that cannot move to Sveltia).
- Required WP-only capability with no Sveltia/Workers equivalent (named plugin/feature, costed).
- Migration risk from WP is demonstrably higher than WP running cost (recorded estimate).

If approved: WP stack, hosting, update/backup duties, and EU gap entries are recorded in the fork ADR-lite before scaffold. No WP stack is built in the template.

## Processors and data map

| Processor | Purpose | Data categories | Storage/processing location | Contract / DPA | Gap note |
|---|---|---|---|---|---|
| Cloudflare Pages + Workers | Hosting, form intake, redirects | | global (self-serve) | | global processing on self-serve |
| Sveltia CMS + Additions | Content editing + GitHub auth | | Durable Object (unpinned jurisdiction) | | unpinned DO; backup defined |
| Resend | Transactional email | | US storage; eu-west-1 sending region | SCC + DPF | US storage disclosed |
| GitHub | Repo + CI + CMS commits | | GitHub.com | | |
| Umami (self-hosted) | Analytics | | owner server | | |
| Supabase / Neon (when used) | Auth / DB | | eu-central-1 / Frankfurt | | |

- [ ] EU gap register filled: gaps, acceptance, revisit triggers

## Backups and restore

- [ ] Backup schedule per layer (content repo, CMS Additions DO export or accepted loss, DB, Umami)
- [ ] Restore drill done and dated (CMS intake restore tested; DB restore tested)
- [ ] Ownership of backup destination recorded

## Credentials

- [ ] Inventory with scope + creation/rotation date (no secret values in repo)
- [ ] Production read-only creds: orchestrator-only custody, separate from executor-accessible files
- [ ] Build/designer/tester have zero production credentials (dev/staging only)
- [ ] Resend: domain-scoped sending keys per client; excluded from agent read-only creds (no read-only key exists)

## Asset licensing

- [ ] All images/fonts/icons licensed and recorded (source, license, alt text)
- [ ] Font license permits web self-hosting (or hosted fallback recorded)

## Stage approvals

- [ ] Demand spec approved (link)
- [ ] Stage roadmap approved (link)
- [ ] Each completed stage: preview deploy + approval evidence on its ticket
- [ ] Next stage authorized by owner explicit say-so (link)
- [ ] Template commit SHA stamped in fork ADR-lite

## Stage-triggered decision rows

| Trigger | Needed? | Decision link | Notes |
|---|---|---|---|
| Payments / Stripe hosted candidate | no (default) | | requires decision row before build |
| SMS | no (default) | | requires decision row before build |
| Calendar sync | no (default) | | requires decision row before build |
| Site search | no (default) | | requires decision row before build |

## Cost and quotas

- [ ] Cost ceiling confirmed; paid triggers listed (4th Resend domain, backup/PITR, Workers limits $5/mo, paid GitHub rulesets)
- [ ] Quota watches enabled: Additions DO 5GB / 100k req/day, Pages 500 builds/mo per account (previews included), Neon Free 20GB account (~20 clients), Resend domain count/cost, Turnstile 20 widgets
- [ ] Umami retention/purge routine recorded

## Handover

- [ ] Handover package delivered: accounts, credentials path (no values), runbooks, gap register, backups, stage approvals
- [ ] Knowledge file current: what / where / why / fallback / processor notes
