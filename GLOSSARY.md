# GLOSSARY.md - Platform and workspace vocabulary

Keep entries 1–3 lines. Add domain terms during `SETUP.md` and whenever `continuous-improvement` spots a term used twice without an entry.

**Platform / business**
- **[FILL: domain term]** - [FILL: definition populated during `SETUP.md`].

**Workspace / brain**
- **brain** - the markdown knowledge base in this repo (`AGENTS.md`, `INIT.md`, `ORCHESTRATOR.md`, `BUSINESS.md`, `SERVICES.md`, `PLATFORM.md`, `ROUTING.md`, `CHECKS.md`, `AUTONOMY.md`, `GLOSSARY.md`, `ARCHITECTURE.md`, `DEPLOY.md`, `ACCESS.md`, `COMMS.md`, `RISK-LOG.md`, `ATTENTION.md`, `RUNBOOKS/`, `DECISIONS/`).
- **seat** - a harness filling a role. Default orchestrator seat = `dsh`; default executor seat = `opencode`. Seats are swappable; the brain is not.
- **context pack** - the assembled set of brain + child service-doc pointers handed to an executor with a brief.

**Tickets and flow**
- **ticket** - the unit of authorized work (from a human request or enabled check). Branch name is `opencode/<ticket-short-name>`. Outbound notification tickets use `<repo>#<YYYYMMDDHHMM>` and live in `TICKETS.json`.
- **Mandate** - the header of a task brief recording what authorized the ticket: scope, strength, policy version (`AUTONOMY.md` commit hash).
- **trigger** - an immutable intake event; the unit of dedup and audit.
- **lane** - routing rung in `opencode/models/<lane>.json` (`build`, `review`, `audits`, `decisions`, `architect`, `planning`, `seo`, `smoke`).
- **record-only** - proactive mode that observes and writes findings without opening PRs or mutating services.
- **attention queue** - `ATTENTION.md`: everything that needs a human decision, one entry per item.
- **TICKETS.json** - gitignored operational index of outbound messages awaiting or closed. Format in `TICKETS.example.json`; legacy `TICKETS.md` migrates on first read.
- **ACTION / REVIEW / BLOCKED / INFO** - notification categories (`COMMS.md`). The first three are ticketed; `INFO` is log-only.
- **L2-dev** - autonomy level permitting feature PR merges to `dev` in dev-capable repos after all pre-merge gates pass. Never production.
- **assert-merged-pr** - production deploy guard verifying that a pushed commit belongs to an owner-merged PR.
- **R0 / R1 / R2 / R3** - risk classes in `RISK-LOG.md`. R0 read-only; R1 dev/repo log-only; R2 async `ACTION` ticket; R3 owner-only or explicit `go`.

**Models / harnesses**
- **dsh** - DeepSeek Harness; default orchestrator seat (web/tui/headless).
- **opencode** - default executor seat; runs `build` agent for implementation and read-only `plan` agent for review, audit, planning, and decisions.
- **opencode-exec** - deterministic wrapper (`scripts/opencode-exec.sh`) that isolates state per ticket, verifies clean git base, safe-attaches `opencode/<ticket>`, and runs the selected lane model.
- **queue-on-exhaustion** - when a lane and its fallbacks are exhausted, the ticket parks in the queue; never switch to an unauthorized paid route.

**Infrastructure**
- **main dir** - the repo main checkout (or the platform root for brain tickets). Zero worktrees: executors run directly in the main checkout on branch `opencode/<ticket>`, max 1 local executor globally and max 1 active task per repo.
- **repo-queue** - the per-repo waiting room (`scripts/repo-queue.sh`), drained in review-first order by `scripts/queue-pump.sh`.
- **oracle** - CI (e.g. GitHub Actions): the objective judge of every PR.
