# DEPLOY.md - Dev & production deployment rules

Answer first: agents may merge to `dev` in dev-capable repos under `L2-dev` gates. Open production PRs only on explicit owner request in main chat; owner always merges.

## Branch map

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

## Dev flow (`L2-dev`)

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

## Prod flow (owner-only merge)

1. Owner sends explicit release request in **main orchestrator chat**.
2. Dispatch `build` executor (`--task-class config`) on ticket `release-<repo-slug>-v<version>` to update `CHANGELOG.md`, version files (`package.json` / `package-lock.json`), `docs/RELEASE_RUNBOOK.md`.
3. Verify release prep from child repo toplevel with `<platform-root>/scripts/release-guard.sh <version> <ticket>`.
4. Open `dev` -> `production` PR with changelog, release SHA, tag, risk, rollback plan.
5. Owner reviews and merges. Agent never merges to production. Validate only with agent prod read-only scoped credentials (orchestrator-only custody); build/designer/tester have zero prod credentials.

## Zero worktrees & serial local execution

- Zero worktrees: run executors in repo main checkout on branch `opencode/<ticket>`.
- Limit to 1 local executor globally, 1 active task per repo; queue extra tickets in `scripts/repo-queue.sh` (reviews first), drain via `scripts/queue-pump.sh`.
- Return repo main checkout to base branch after every task; keep `opencode/<ticket>` branch for history.

## Rollback

- Dev: revert merge commit via new PR; merge; redeploy dev.
- Prod: open revert PR to `production`; owner merges; redeploy prod. Never force-push production branch.
- Record every rollback in `RISK-LOG.md`. Find per-layer rollback (Pages, Worker, CMS content, DB, DNS) in `docs/OPS_PACK.md`.
