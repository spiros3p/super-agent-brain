# DEPLOY.md - Dev & production deployment rules

Answer first: agents may merge to `dev` in dev-capable repos under `L2-dev` gates. Production PRs are opened only on explicit owner request in the main chat and are always merged by the owner.

## Branch map

Populate during `SETUP.md` after inspecting moved/cloned child repositories:

| Repo | Default branch | Prod branch | Dev deploy | Prod deploy |
|---|---|---|---|---|
| [FILL: e.g. web-app] | `dev` (or `main`) | `production` (or `main`) | [FILL: e.g. push `dev` -> dev workflow] | [FILL: e.g. merged-PR guard + push `production`] |

Repos without a live dev deploy stay at `L1` (propose PRs only; human merges).

### Website forks (client sites)

- `production` = Pages production branch. Promotion from `dev` is owner-only (owner merges the PR).
- `dev` = repo default and integration branch: agent pipeline merges, Pages previews (noindex), CMS publish branch during development. At launch it flips to `production` as a recorded delegated content exception.
- PRs target `dev`; `scripts/pr-merge.sh` always refuses `production` base (owner merges production PRs directly).
- Pipeline: build -> tester -> review -> merge. Designer/tester roles are local-only; `scripts/pr-create.sh --role designer|tester|build` stamps `- Role:` and enforces `.opencode-scope.json` scope. Previews stay noindex.
- Forks are frozen at the template commit for v1 (stamped in fork ADR-lite). Ops details: `docs/OPS_PACK.md`. Remaining docs: `templates/`.

## Dev flow (`L2-dev`)

1. Lock the repo; one active task only.
2. Main checkout at `<repo-main-dir>` (or platform root for brain tickets); `scripts/opencode-exec.sh` refreshes `origin/HEAD`, requires a clean tree, and safe-attaches `opencode/<ticket>` (never `-B`).
3. Implement, test locally, commit on `opencode/<ticket>`.
4. Open a PR to the repo's default dev branch using `scripts/pr-create.sh` (fail-closed `## Agents & models` footer, audited by `scripts/check-pr-provenance.sh`).
5. Run the external `review` lane (`scripts/opencode-exec.sh --lane review --ticket <short> --dir <repo-main-dir> --task-class review -- "<review brief>"`).
6. Pre-merge gates (ALL must hold):
   - PR open and linked to a ticket.
   - Local verification green and PR CI green.
   - All `review`-lane findings fixed in `build` or explicitly waived by the owner.
   - No never-list item in the diff (`AUTONOMY.md`).
   - `RISK-LOG.md` line written.
7. Merge to `dev` with `scripts/pr-merge.sh` (stamps Reviewer, enforces role scope, refuses `production` base and any base outside `PR_MERGE_ALLOWED_BASES` (default `dev`)), wait for dev deploy workflow, verify the dev URL/flow, record/send `REVIEW` ticket, then release the repo lock.

## Prod flow (owner-only merge)

1. Owner sends an explicit release request in the **main orchestrator chat**.
2. Dispatch a `build` executor (`--task-class config`) on ticket `release-<repo-slug>-v<version>` to update `CHANGELOG.md`, version files (`package.json` / `package-lock.json`), and `docs/RELEASE_RUNBOOK.md`.
3. Verify release prep from the child repo toplevel with `<platform-root>/scripts/release-guard.sh <version> <ticket>`.
4. Open the `dev` -> `production` PR with changelog, release SHA, tag, risk, and rollback plan.
5. Owner reviews and merges. Agent never merges to production. Agent prod read-only scoped credentials may validate only (orchestrator-only custody); build/designer/tester have zero prod credentials.

## Zero worktrees & serial local execution

- Zero worktrees: executors run in the repo main checkout on branch `opencode/<ticket>`.
- Max 1 local executor globally, max 1 active task per repo; extra tickets queue in `scripts/repo-queue.sh` (reviews first) and drain via `scripts/queue-pump.sh`.
- Return the repo main checkout to its base branch at the end of every task; keep `opencode/<ticket>` branch for history.

## Rollback

- Dev: revert the merge commit with a new PR; merge; dev redeploys.
- Prod: open a revert PR to `production`; owner merges; prod redeploys. Never force-push a production branch.
- Record every rollback in `RISK-LOG.md`. Per-layer rollback (Pages, Worker, CMS content, DB, DNS) is in `docs/OPS_PACK.md`.
