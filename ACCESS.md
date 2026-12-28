# ACCESS.md - Who can do what & token custody

Answer first: owner keeps production, secrets, DNS/CDN, server root access. Agent gets repo write (prefer dedicated non-admin machine user), dev env access, zero production credentials.

## Rights matrix

| Area | Owner | Agent | Notes |
|---|---|---|---|
| GitHub | org/repo admin | dedicated machine user or scoped PAT (no admin) | use `scripts/gh-agent.sh` when configured |
| Branches | all | feature branches (`opencode/<ticket>`), `dev` merge (`L2-dev`) | production PR only; owner merges |
| CI / GitHub Actions | admin | read runs | no prod secrets in agent env |
| Production secrets | yes | request + verify presence only | secret values never enter repo, chat, or logs |
| Cloud / CDN / DNS / VPS | yes | no | owner-only |

## Token custody

- **GitHub agent token** (optional dedicated machine user): store in `~/.config/<workspace-slug>/gh-agent.env` (`chmod 600`) with `GH_TOKEN=...`; invoke via `scripts/gh-agent.sh`.
- Agent token scope: minimum classic set `{repo}` (+`workflow` only when pushing `.github/workflows` changes); never `admin*`, `*org*`, or `delete_repo`. Verify with `scripts/doctor.sh --network` (writes the token-scope snapshot `dispatch-guard.sh` enforces; fresh FAIL blocks all lanes).
- The `protect-main` branch ruleset is owner-run only (agent token lacks admin by design); `scripts/init.sh` prints the one-time `gh api` command — never run it with the agent token.
- **Harness provider credentials**: store in `~/.local/share/opencode/auth.json` (`chmod 600`); read by `scripts/dsh-orchestrator.sh`, `scripts/opencode-exec.sh`, `scripts/quota-meter.sh`, `scripts/digest.sh`. Never print or commit.
- **Production read-only access** (when granted): read-only, scoped; orchestrator-only custody, store separately from executor-accessible files; inventory record scope + rotation date. Build, designer, tester get zero production credentials (dev/staging only).
- **Notification / webhook credentials** (optional): store in `~/.config/<workspace-slug>/agent.env` (`chmod 600`) for `NOTIFY_WEBHOOK_URL` / `NOTIFY_TOKEN`. For Windmill notify, set script-scoped `WM_NOTIFY_TOKEN` in `~/.config/<workspace-slug>/windmill.env` (`chmod 600`); never use broad `WM_AGENT_TOKEN` for notification runs.
- **Remote runner password** (optional): store in `~/.config/<workspace-slug>/opencode-runner.env` (`chmod 600`). Pass to `curl` via stdin only (`curl -K -`), never argv.
- **Secret registry keyfile** (when the registry is encrypted at rest): operator-created at `~/.config/<workspace-slug>/registry.key` (`chmod 600`, e.g. `openssl rand -hex 32`); `scripts/secret-registry.sh` never creates it silently and dies 64 without it in encrypted mode — migrate with `scripts/secret-registry.sh encrypt`, rotate with `rekey --keyfile <new-keyfile>`.
- Registry encryption protects backups/copies of the state dir and accidental inclusion only: a same-UID reader can read the keyfile, and openssl `enc` is unauthenticated (no MAC); plaintext legacy registries (`secrets.tsv` without `.enc`) are `doctor.sh`-WARNed until migrated.

## Owner-only actions

Production merge/deploy, secret creation, cloud/CDN/DNS administration, payments/billing, GDPR/PII exports or deletions, mass sends, database schema migrations, changes to `AUTONOMY.md`.

## Audit trail

- `RISK-LOG.md`: authoritative actions, rollback path.
- `TICKETS.json`: outbound notifications awaiting or closed.
- `.opencode-exec/dispatch-log.tsv`: every executor dispatch with lane, agent, model, ticket, task-class, flagship reason.
- Git history: every branch, review, merge, revert.
