# RISK-LOG.md - Authoritative actions and rollback ledger

Answer first: every action that changes shared state gets a row. R2/R3 actions open an `ACTION` ticket first and wait for the owner in the main chat. Never log a secret value.

## Risk classes

| Class | Meaning | Examples | Approval |
|---|---|---|---|
| R0 | read-only | inspect, fetch, run tests, read logs | none |
| R1 | repo / dev | branch, commit, PR, merge to `dev`, dev deploy, brain docs PR | none; log one row here |
| R2 | prod-adjacent | production PR, deploy workflow or guard change, secret rotation request, identity change | `ACTION` ticket; park until owner reply |
| R3 | destructive / irreversible | production merge/deploy, DB schema migration, mass send, DNS/CDN change, data deletion | owner-only or explicit `go`; never autonomous |

## Log

| Date | Ticket | Class | Action | Scope | Approval | Rollback | Evidence |
|---|---|---|---|---|---|---|---|
| 2026-12-24 | caveman-total | R1 | Revert merges #22-#27 on `main`; re-land total diff as combined PR #28 (`654c07a`), final tree identical to `15a719b` | super-agent-brain `main` | owner main-chat | Revert PR #28 merge (tree back to `b165075`) | PR #28; `git diff 15a719b HEAD` empty at landing |
| 2026-12-24 | ponytail-audit2 | R3 | Prune local executor state: delete 18 merged-ticket dirs under `.opencode-exec/` (audit2-*, audit3-*, Dec 16–20 tickets), 102MB→15MB; dispatch-log/verdicts/jobs/queue/locks kept | local gitignored state only | owner main-chat explicit go | None (session state unrecoverable; dispatch evidence in `dispatch-log.tsv` kept) | This PR #29; before/after `du` 102M→15M |
| 2026-12-24 | ponytail-audit2 | R3 | Delete merged branch refs: 26 local + 26 remote `opencode/*` (all ancestors of `main`); spared `ponytail-audit2` (PR #29) + `caveman-total` (rollback evidence); no working files touched, commits remain in `main` history | refs only (`.git` + GitHub) | owner main-chat explicit go naming deletion | Recreate ref from `main` ancestor SHA (`git branch <name> <sha>`) | This PR #29; remaining refs: `main`, `caveman-total`, `ponytail-audit2` |
| 2026-12-29 | local-only-sessions | R1 | ADR-015 local-only execution landed: epic steps R1–R4 + final fixes complete (remote executor family deleted, global executor caps/RAM machinery removed, persistent per-(repo,role) sessions + per-(repo,ticket) run state, per-repo parallel pump). Residual accepted: session DBs accumulate cross-ticket context incl. echoed secrets; sqlite DBs sit outside the transcript sweep (role-dir + per-run text logs are swept), no auto-purge (manual role-dir delete resets), unbounded cross-repo parallelism OOM exposure accepted | `DECISIONS/ADR-015-local-only-execution.md`, `DECISIONS/README.md`, `scripts/opencode-exec.sh`, `scripts/queue-pump.sh` | owner main-chat | Delete `.opencode-exec/sessions/<queue_slug(repo)>__<role>/` role dirs (manual reset/purge); revert epic PRs to restore remote/cap behavior | epic PRs #93 (R0 ADR), #94 (R1 remote deletion), #95 (R2 caps), #96 (R3 sessions), #97 (R4 docs), #99 (finalfix) on `epic/local-only-sessions`; `epics/local-only-sessions/PLAN.md` |
