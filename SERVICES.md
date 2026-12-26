# SERVICES.md - Platform service index

> Orchestrator reads this file to know what exists, where lives, where agent instructions are. Per-service docs (`AGENTS.md`, skills listing, `ARCHITECTURE.md`) stay inside each service repo — never duplicate them here.
> Populate table during `SETUP.md` after moving/cloning platform repos into workspace root.

| Service | Stack | Domain / entry point | Deploys via | Agent entry |
|---|---|---|---|---|
| [FILL: e.g. web-app] | [FILL: e.g. Next.js / Angular / React] | [FILL: e.g. app.example.com] | [FILL: e.g. GitHub Actions (dev + prod)] | `<service>/AGENTS.md` |
| [FILL: e.g. api-service] | [FILL: e.g. Node / Python / Go] | [FILL: e.g. api.example.com] | [FILL: e.g. GitHub Actions (dev + prod)] | `<service>/AGENTS.md` |

## Infrastructure

| Piece | Notes |
|---|---|
| Database | [FILL: e.g. Postgres / MySQL / Supabase] |
| Cache / Queue | [FILL: e.g. Redis / BullMQ] |
| CDN / DNS / WAF | [FILL: e.g. Cloudflare] |
| Error tracking | [FILL: e.g. Sentry org/project] |
| Uptime monitoring | [FILL: e.g. Uptime Kuma / BetterStack] |
| CI/CD | [FILL: e.g. GitHub Actions] |

## Remotes and paths

`SETUP.md` populates this section and `scripts/workspace.conf` automatically:

- [FILL: `<service-dir>: <git-remote-url>`]
- Server SSH alias: [FILL: optional]
- Error tracker org/project slugs: [FILL: optional]
- Uptime monitor URL: [FILL: optional]

## Conventions

- **Polyrepo in one workspace**: each service is plain git clone inside workspace root (never git submodules; never subtrees), listed in `.gitignore` and `scripts/workspace.conf`.
- **Zero worktrees**: one main checkout per repo, one active task per repo. Branch `opencode/<ticket>` from latest default branch; safe-attach (never `-B`). Keep branch after merge. See `DEPLOY.md`.
- **Autonomy**: dev deploy is `L2-dev` for dev-capable repos; production is owner-only. See `AUTONOMY.md` and `DEPLOY.md`.
