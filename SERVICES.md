# SERVICES.md - Platform service index

> Orchestrator reads this file to know what exists, where lives, where agent instructions are. Per-service docs (`AGENTS.md`, skills listing, `ARCHITECTURE.md`) stay inside each service repo — never duplicate them here.
> Populate table during `SETUP.md` after moving/cloning platform repos into workspace root.

| Service | Stack | Domain / entry point | Deploys via | Agent entry |
|---|---|---|---|---|
| (populate during SETUP.md: e.g. web-app) | (populate during SETUP.md: e.g. Next.js / Angular / React) | (populate during SETUP.md: e.g. app.example.com) | (populate during SETUP.md: e.g. GitHub Actions (dev + prod)) | `<service>/AGENTS.md` |
| (populate during SETUP.md: e.g. api-service) | (populate during SETUP.md: e.g. Node / Python / Go) | (populate during SETUP.md: e.g. api.example.com) | (populate during SETUP.md: e.g. GitHub Actions (dev + prod)) | `<service>/AGENTS.md` |

## Infrastructure

| Piece | Notes |
|---|---|
| Database | (populate during SETUP.md: e.g. Postgres / MySQL / Supabase) |
| Cache / Queue | (populate during SETUP.md: e.g. Redis / BullMQ) |
| CDN / DNS / WAF | (populate during SETUP.md: e.g. Cloudflare) |
| Error tracking | (populate during SETUP.md: e.g. Sentry org/project) |
| Uptime monitoring | (populate during SETUP.md: e.g. Uptime Kuma / BetterStack) |
| CI/CD | (populate during SETUP.md: e.g. GitHub Actions) |

## Remotes and paths

`SETUP.md` populates this section and `scripts/workspace.conf` automatically:

- (populate during SETUP.md: `<service-dir>: <git-remote-url>`)
- Server SSH alias: (populate during SETUP.md: optional)
- Error tracker org/project slugs: (populate during SETUP.md: optional)
- Uptime monitor URL: (populate during SETUP.md: optional)

## Conventions

- **Polyrepo in one workspace**: each service is plain git clone inside workspace root (never git submodules; never subtrees), listed in `.gitignore` and `scripts/workspace.conf`.
- **Zero worktrees**: one main checkout per repo, one active task per repo. Branch `opencode/<ticket>` from latest default branch; safe-attach (never `-B`). Keep branch after merge. See `DEPLOY.md`.
- **Autonomy**: dev deploy is `L2-dev` for dev-capable repos; production is owner-only. See `AUTONOMY.md` and `DEPLOY.md`.
