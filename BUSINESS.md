# BUSINESS.md - Platform mission, users, and hard business rules

> Orchestrator treats every rule here hard constraint for product, engineering, SEO, content. Populated during `SETUP.md`.

## The brief

(populate during SETUP.md: Platform do what? Primary users/customers who? Business model what?)

## Derived facts the orchestrator uses

- **Current state**: (populate during SETUP.md: stage, markets, scale, active platforms)
- **Audiences**: (populate during SETUP.md: primary user/customer segments)
- **KPIs that matter**: (populate during SETUP.md: 3-5 core product/business metrics matter, not vanity)

## Hard business rules (never violate, never "optimize" around)

1. (populate during SETUP.md: Hard rule 1 — e.g. core trust, privacy, pricing invariant)
2. (populate during SETUP.md: Hard rule 2 — e.g. data integrity, customer boundary)
3. (populate during SETUP.md: Hard rule 3 — proposal touching invariants requires explicit human decision in `DECISIONS/`)

## Vocabulary

Keep entries 1–3 lines. Add domain terms during `SETUP.md` and when `continuous-improvement` spots a term used twice without an entry.

### Platform / business
- **(populate during SETUP.md: domain term)** - (populate during SETUP.md: definition populated during `SETUP.md`).

### Workspace / brain
- **brain** - markdown knowledge base in repo (`AGENTS.md`, `INIT.md`, `ORCHESTRATOR.md`, `BUSINESS.md`, `PLATFORM.md`, `ROUTING.md`, `CHECKS.md`, `AUTONOMY.md`, `OPERATIONS.md`, `RISK-LOG.md`, `ATTENTION.md`, `RUNBOOKS.md`, `DECISIONS/`).
- **seat** - harness filling role. Default orchestrator seat = `dsh`; default executor seat = `opencode`. Seats swappable; brain not.
- **context pack** - assembled brain + child service-doc pointers handed to executor with brief.

### Tickets and flow
- **ticket** - unit of authorized work (from human request or enabled check). Branch `opencode/<ticket-short-name>`. Outbound notification tickets use `<repo>#<YYYYMMDDHHMM>` and live in `TICKETS.json`.
- **Mandate** - header of task brief recording what authorized ticket: scope, strength, policy version (`AUTONOMY.md` commit hash).
- **trigger** - immutable intake event; unit of dedup and audit.
- **lane** - routing rung in `opencode/models/<lane>.json` (`build`, `review`, `audits`, `decisions`, `architect`, `planning`, `seo`, `smoke`).
- **record-only** - proactive mode: observes and writes findings, opens no PRs, mutates no services.
- **attention queue** - `ATTENTION.md`: everything needing human decision, one entry per item.
- **TICKETS.json** - gitignored operational index of outbound messages awaiting or closed. Format in `TICKETS.example.json`; legacy `TICKETS.md` migrates on first read.
- **ACTION / REVIEW / BLOCKED / INFO** - notification categories (`OPERATIONS.md` §Comms & ticket index). First three ticketed; `INFO` log-only.
- **L2-dev** - autonomy permitting feature PR merges to `dev` in dev-capable repos after all pre-merge gates pass. Never production.
- **assert-merged-pr** - production deploy guard verifying pushed commit belongs to owner-merged PR.
- **R0 / R1 / R2 / R3** - risk classes in `RISK-LOG.md`. R0 read-only; R1 dev/repo log-only; R2 async `ACTION` ticket; R3 owner-only or explicit `go`.

### Models / harnesses
- **dsh** - DeepSeek Harness; default orchestrator seat (web/tui/headless).
- **opencode** - default executor seat; runs `build` agent for implementation and read-only `plan` agent for review, audit, planning, decisions.
- **opencode-exec** - deterministic wrapper (`scripts/opencode-exec.sh`) isolates evidence state per (repo,ticket) (`runs/<queue_slug(repo)>__<ticket>/`), runs persistent per-(repo×role) model sessions, verifies clean git base, safe-attaches `opencode/<ticket>`, runs selected lane model.
- **queue-on-exhaustion** - lane + fallbacks exhausted → ticket parks in queue; never switch to unauthorized paid route.

### Infrastructure
- **main dir** - repo main checkout (or platform root for brain tickets). Zero worktrees: executors run directly in main checkout on branch `opencode/<ticket>`; no global cap, max 1 active task per repo, parallel across repos (`DECISIONS/ADR-015-local-only-execution.md`).
- **repo-queue** - per-repo waiting room (`scripts/repo-queue.sh`), drained review-first by `scripts/queue-pump.sh`.
- **oracle** - CI (e.g. GitHub Actions): objective judge of every PR.
