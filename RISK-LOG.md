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
