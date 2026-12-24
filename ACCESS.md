# ACCESS.md - Who can do what & token custody

Answer first: owner keeps production, secrets, DNS/CDN, and server root access. Agent gets repo write (preferably via a dedicated non-admin machine user), dev environment access, and zero production credentials.

## Rights matrix

| Area | Owner | Agent | Notes |
|---|---|---|---|
| GitHub | org/repo admin | dedicated machine user or scoped PAT (no admin) | use `scripts/gh-agent.sh` when configured |
| Branches | all | feature branches (`opencode/<ticket>`), `dev` merge (`L2-dev`) | production PR only; owner merges |
| CI / GitHub Actions | admin | read runs | no prod secrets in agent env |
| Production secrets | yes | request + verify presence only | secret values never enter repo, chat, or logs |
| Cloud / CDN / DNS / VPS | yes | no | owner-only |

## Token custody

- **GitHub agent token** (optional dedicated machine user): store in `~/.config/<workspace-slug>/gh-agent.env` (`chmod 600`) with `GH_TOKEN=...`, invoked via `scripts/gh-agent.sh`.
- **Harness provider credentials**: `~/.local/share/opencode/auth.json` (`chmod 600`). Read by `scripts/dsh-orchestrator.sh`, `scripts/opencode-exec.sh`, `scripts/quota-meter.sh`, and `scripts/digest.sh`. Never printed or committed.
- **Production read-only access** (when granted): read-only and scoped, orchestrator-only custody stored separately from executor-accessible files; inventory records scope + rotation date. Build, designer, and tester get zero production credentials (dev/staging only).
- **Notification / webhook credentials** (optional): `~/.config/<workspace-slug>/agent.env` (`chmod 600`) for `NOTIFY_WEBHOOK_URL` / `NOTIFY_TOKEN`. For Windmill notify, set the script-scoped `WM_NOTIFY_TOKEN` in `~/.config/<workspace-slug>/windmill.env` (`chmod 600`); the broad `WM_AGENT_TOKEN` is not used for notification runs.
- **Remote runner password** (optional): `~/.config/<workspace-slug>/opencode-runner.env` (`chmod 600`). Passed to `curl` via stdin only (`curl -K -`), never argv.

## Owner-only actions

Production merge/deploy, secret creation, cloud/CDN/DNS administration, payments/billing, GDPR/PII exports or deletions, mass sends, database schema migrations, and changes to `AUTONOMY.md`.

## Audit trail

- `RISK-LOG.md`: authoritative actions and rollback path.
- `TICKETS.json`: outbound notifications awaiting or closed.
- `.opencode-exec/dispatch-log.tsv`: every executor dispatch with lane, agent, model, ticket, task-class, and flagship reason.
- Git history: every branch, review, merge, and revert.
