# SERVICES.md - Platform service index

> The orchestrator reads this file to know what exists, where it lives, and where its agent instructions are. Per-service docs (`AGENTS.md`, skills listing, `ARCHITECTURE.md`) stay inside each service repo — never duplicate them here.
> Populate this table during `SETUP.md` after moving or cloning your platform repositories into the workspace root.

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

Populated automatically by `SETUP.md` into this section and `scripts/workspace.conf`:

- [FILL: `<service-dir>: <git-remote-url>`]
- Server SSH alias: [FILL: optional]
- Error tracker org/project slugs: [FILL: optional]
- Uptime monitor URL: [FILL: optional]

## Conventions

- **Polyrepo in one workspace**: each service is a plain git clone inside this workspace root (never git submodules; never subtrees) and listed in `.gitignore` and `scripts/workspace.conf`.
- **Zero worktrees**: one main checkout per repo, one active task per repo. Branch `opencode/<ticket>` from the latest default branch; safe-attach (never `-B`). Keep the branch after merge. See `DEPLOY.md`.
- **Autonomy**: dev deploy is `L2-dev` for dev-capable repos; production is owner-only. See `AUTONOMY.md` and `DEPLOY.md`.
