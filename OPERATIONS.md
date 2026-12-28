# OPERATIONS.md - Access, deploy, and outbound notifications

## Access & token custody

Answer first: owner keeps production, secrets, DNS/CDN, server root access. Agent gets repo write (prefer dedicated non-admin machine user), dev env access, zero production credentials.

### Rights matrix

| Area | Owner | Agent | Notes |
|---|---|---|---|
| GitHub | org/repo admin | dedicated machine user or scoped PAT (no admin) | use `scripts/gh-agent.sh` when configured |
| Branches | all | feature branches (`opencode/<ticket>`), `dev` merge (`L2-dev`) | production PR only; owner merges |
| CI / GitHub Actions | admin | read runs | no prod secrets in agent env |
| Production secrets | yes | request + verify presence only | secret values never enter repo, chat, or logs |
| Cloud / CDN / DNS / VPS | yes | no | owner-only |

### Token custody

- **GitHub agent token** (optional dedicated machine user): store in `~/.config/<workspace-slug>/gh-agent.env` (`chmod 600`) with `GH_TOKEN=...`; invoke via `scripts/gh-agent.sh`.
- Agent token scope: minimum classic set `{repo}` (+`workflow` only when pushing `.github/workflows` changes); never `admin*`, `*org*`, or `delete_repo`. Verify with `scripts/doctor.sh --network` (writes the token-scope snapshot `dispatch-guard.sh` enforces; fresh FAIL blocks all lanes).
- The `protect-main` branch ruleset is owner-run only (agent token lacks admin by design); `scripts/init.sh` prints the one-time `gh api` command — never run it with the agent token.
- **Harness provider credentials**: store in `~/.local/share/opencode/auth.json` (`chmod 600`); read by `scripts/dsh-orchestrator.sh`, `scripts/opencode-exec.sh`, `scripts/quota-meter.sh`, `scripts/digest.sh`. Never print or commit.
- **Production read-only access** (when granted): read-only, scoped; orchestrator-only custody, store separately from executor-accessible files; inventory record scope + rotation date. Build, designer, tester get zero production credentials (dev/staging only).
- **Notification / webhook credentials** (optional): store in `~/.config/<workspace-slug>/agent.env` (`chmod 600`) for `NOTIFY_WEBHOOK_URL` / `NOTIFY_TOKEN`. For Windmill notify, set script-scoped `WM_NOTIFY_TOKEN` in `~/.config/<workspace-slug>/windmill.env` (`chmod 600`); never use broad `WM_AGENT_TOKEN` for notification runs.
- **Remote runner password** (optional): store in `~/.config/<workspace-slug>/opencode-runner.env` (`chmod 600`). Pass to `curl` via stdin only (`curl -K -`), never argv.
- **Secret registry keyfile** (when the registry is encrypted at rest): operator-created at `~/.config/<workspace-slug>/registry.key` (`chmod 600`, e.g. `openssl rand -hex 32`); `scripts/secret-registry.sh` never creates it silently and dies 64 without it in encrypted mode — migrate with `scripts/secret-registry.sh encrypt`, rotate with `rekey --keyfile <new-keyfile>`.
- Registry encryption protects backups/copies of the state dir and accidental inclusion only: a same-UID reader can read the keyfile, and openssl `enc` is unauthenticated (no MAC); plaintext legacy registries (`secrets.tsv` without `.enc`) are `doctor.sh`-WARNed until migrated.

### Owner-only actions

Production merge/deploy, secret creation, cloud/CDN/DNS administration, payments/billing, GDPR/PII exports or deletions, mass sends, database schema migrations, changes to `AUTONOMY.md`.

### Audit trail

- `RISK-LOG.md`: authoritative actions, rollback path.
- `TICKETS.json`: outbound notifications awaiting or closed.
- `.opencode-exec/dispatch-log.tsv`: every executor dispatch with lane, agent, model, ticket, task-class, flagship reason.
- Git history: every branch, review, merge, revert.

## Deploy rules

Answer first: agents may merge to `dev` in dev-capable repos under `L2-dev` gates. Open production PRs only on explicit owner request in main chat; owner always merges.

### Branch map

Populate during `SETUP.md` after inspecting moved/cloned child repos:

| Repo | Default branch | Prod branch | Dev deploy | Prod deploy |
|---|---|---|---|---|
| (populate during SETUP.md: e.g. web-app) | `dev` (or `main`) | `production` (or `main`) | (populate during SETUP.md: e.g. push `dev` -> dev workflow) | (populate during SETUP.md: e.g. merged-PR guard + push `production`) |

Repos without live dev deploy stay `L1` (propose PRs only; human merges).

### Website forks (client sites)

- `production` = Pages production branch. Promote from `dev` owner-only; owner merges PR.
- `dev` = repo default/integration branch: agent pipeline merges; Pages previews (noindex); CMS publish branch during development. At launch flip to `production` as recorded delegated content exception.
- PRs target `dev`; `scripts/pr-merge.sh` always refuses `production` base (owner merges production PRs directly).
- Pipeline: build -> tester -> review -> merge. Keep designer/tester roles local-only; `scripts/pr-create.sh --role designer|tester|build` stamps `- Role:`, enforces `.opencode-scope.json` scope. Keep previews noindex.
- Freeze forks at template commit for v1 (stamp in fork ADR-lite). Find ops details in `docs/OPS_PACK.md`; find remaining docs in `templates/`.

### Dev flow (`L2-dev`)

1. Lock repo; keep one active task only.
2. Main checkout at `<repo-main-dir>` (or platform root for brain tickets); `scripts/opencode-exec.sh` refreshes `origin/HEAD`, requires clean tree, safe-attaches `opencode/<ticket>` (never `-B`).
3. Implement, test locally, commit on `opencode/<ticket>`.
4. Open PR to repo default dev branch with `scripts/pr-create.sh` (fail-closed `## Agents & models` footer, audited by `scripts/check-pr-provenance.sh`).
5. Run external `review` lane (`scripts/opencode-exec.sh --lane review --ticket <short> --dir <repo-main-dir> --task-class review -- "<review brief>"`).
6. Pre-merge gates (ALL must hold):
   - Keep PR open, linked to ticket.
   - Keep local verification and PR CI green.
   - Fix all `review`-lane findings in `build` or get explicit owner waiver.
   - Exclude never-list items from diff (`AUTONOMY.md`).
   - Write `RISK-LOG.md` line.
7. Merge to `dev` with `scripts/pr-merge.sh` (stamps Reviewer, enforces role scope, refuses `production` base and any base outside `PR_MERGE_ALLOWED_BASES` (default `dev`)), wait for dev deploy workflow, verify dev URL/flow, record/send `REVIEW` ticket, then release repo lock.

### Prod flow (owner-only merge)

1. Owner sends explicit release request in **main orchestrator chat**.
2. Dispatch `build` executor (`--task-class config`) on ticket `release-<repo-slug>-v<version>` to update `CHANGELOG.md`, version files (`package.json` / `package-lock.json`), `docs/RELEASE_RUNBOOK.md`.
3. Verify release prep from child repo toplevel with `<platform-root>/scripts/release-guard.sh <version> <ticket>`.
4. Open `dev` -> `production` PR with changelog, release SHA, tag, risk, rollback plan.
5. Owner reviews and merges. Agent never merges to production. Validate only with agent prod read-only scoped credentials (orchestrator-only custody); build/designer/tester have zero prod credentials.

### Zero worktrees & local execution cap

- Zero worktrees: run executors in repo main checkout on branch `opencode/<ticket>`.
- Default 1 local executor globally, up to `LOCAL_MAX_EXECUTORS` when configured (`SABO_LOCAL_WORKERS` env wins), 1 active task per repo; queue extra tickets in `scripts/repo-queue.sh` (reviews first), drain via `scripts/queue-pump.sh`.
- Return repo main checkout to base branch after every task; keep `opencode/<ticket>` branch for history.

### Rollback

- Dev: revert merge commit via new PR; merge; redeploy dev.
- Prod: open revert PR to `production`; owner merges; redeploy prod. Never force-push production branch.
- Record every rollback in `RISK-LOG.md`. Find per-layer rollback (Pages, Worker, CMS content, DB, DNS) in `docs/OPS_PACK.md`.

## Comms & ticket index

> Outbound notifications (Telegram / webhook via `scripts/ticket.sh`) **optional**, disabled until configured during `SETUP.md`. Even without external webhook, `TICKETS.json` works locally as structured action/review/blocked ledger.

Answer first: outbound notifications one-way (inform only). Owner replies in main orchestrator chat with `<repo>#<YYYYMMDDHHMM> <answer>`. Outbound channels never authorize production or scope.

### Categories

| Category | Use | Ticketed in `TICKETS.json` |
|---|---|---|
| `ACTION` | Owner must do something: merge a prod PR, create a secret, approve an R2/R3 action | yes |
| `REVIEW` | Dev deploy or PR ready for human verification | yes |
| `BLOCKED` | Agent needs a decision, missing credential, or scope clarification | yes |
| `INFO` | Digest, completed background check, FYI | no |

### Ticket ID format

`<repo>#<YYYYMMDDHHMM>` in configured timezone (default `UTC` or `TZ`), lowercase repo name:

- `web-app#202611251200`
- Same repo and minute: `-2`, `-3`
- Generated via `scripts/ticket.sh`, never hand-numbered.

### Reply protocol

Owner replies in **main orchestrator chat**:
`<ticket-id> <answer>` (e.g. `web-app#202611251200 approved`).
Orchestrator records reply via `scripts/ticket.sh reply <ticket-id> "<answer>"`, executes unblocked step, closes ticket via `scripts/ticket.sh close <ticket-id>`.
