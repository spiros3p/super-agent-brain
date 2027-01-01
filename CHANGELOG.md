# Changelog

All notable changes to this repo recorded here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html).

Pre-0.1.0 development is not recorded in this changelog; history before the versioning baseline lives in git log / PRs only.

## [1.0.1] - 2027-01-02

### Fixed

- GLM whole-epic review follow-ups: `check-model-routing.sh` now also mirrors `sabo.toml [lanes]` against lane files (missing toml = WARN, mismatch = FAIL) with ROUTING/ORCHESTRATOR doctrine notes; doctor timeout tier re-keyed off the dead `EXEC_TIMEOUT_SEC` key and `pgrep` dropped to WARN; runner `tree_digest` hashes untracked file contents again (bash parity, symlink-safe, size-capped); `sabo` shim accepts the documented leading `--config <path>` form; worker prunes finished threads each poll and runs session GC hourly. [1.0.0] entry wording corrected (46 parity scenarios; quota timeouts described without the deleted pump).

## [1.0.0] - 2027-01-01

### Added

- Python runner (`scripts/sabo.py`, stdlib + SQLite, ~1,450 lines): `sabo add/run/status/log/retry/worker/init`. Owns the whole loop — build, verify gate (same-session repairs, `UNVERIFIED` never done), wrapper-bound review with reject-repair rounds, provider fallback once, guarded commit/push (both scanners, remote==local verified), PR creation. Per-repo locking by canonical repo identity (symlink-safe), CAS state transitions with start journal + startup recovery, `SABO_RUN_ID` orphan kill, 7-day session GC, trust-preamble injection, brief secret/length gates, secret-registry redaction at rest, `gh-agent.env` loading. Proven by a 46-scenario black-box parity suite (stub binaries, local bare remotes).
- Post-build verify gate semantics (Bash era, carried into the runner): repo verify command runs after the agent exits; failure feeds the last 100 lines back to the same session (max 2 repairs); no verify command configured means `UNVERIFIED`, never `done`.

### Changed (breaking, pre-1.0)

- Work-loss bundle: agent-made commits are unwound (`reset --soft` to pre-spawn HEAD) and re-committed through the normal scan/push path; clean-but-unpushed branches are range-scanned and pushed; success requires remote SHA == local SHA. Ticket resume order is local → `origin/opencode/<ticket>` → base (divergence stops pre-spawn). Refused non-credential commits save a scanned `0600` patch, reset to base, and free the repo (credential blocks keep no-patch quarantine). Scaffold limits relaxed: lockfiles exempt, counts warn-only, junk refusal narrowed to `node_modules`/`__pycache__`/`.DS_Store`, secret-name refusal narrowed to real secret files.
- Sessions are per repo × role × ticket (was per repo × role); repair/retry of a ticket keeps its session. No global concurrency cap (per-repo lock only).
- Rejected reviews enter a repair loop (findings → build repair → verify → re-review, max 2 rounds) instead of ending `done`; unverified reviews block as mechanic-loss. Transient provider failures get one `-fallback` attempt with partial work restored through the guarded commit path. Repos without a remote run local-only (`local commit only`).
- Reviews are wrapper-bound (C5): the wrapper injects the diff and binds the verdict to the dispatch head; reviewers return status + findings only. Legacy `SABO_FILES` rows remain readable read-only.
- Merge eligibility is local verify evidence at the exact head SHA (E7); CI-rollup and ruleset requirements no longer block merges (doctor keeps ruleset as WARN). PR-only merging: no auto-merge.
- Ops: quota refresh via `scripts/quota-meter.sh` (bounded curl timeouts in quota-meter.sh); opencode pinned (`@opencode/cli@2.7.0`) with doctor `--standalone` flag check; secret scanner gains a hyphen-safe `KEY`/`*_KEY` assignment rule.

### Removed

- Wave-3 Bash stack after runner parity: queue/pump/exec/PR/init scripts and suites (~16k lines). `scripts/sabo` shim routes to the runner; `doctor.sh` stays Bash.
- Wave-2 governance/evidence stack: role-scope, provenance/model checks, delivery receipt, governor, token-scope, brief-fence, brief lint, owner-confirm approval protocol (ADR-016 amended, ADR-017 superseded).
- Wave-2 isolation extras: sandbox uid drop, model proxy, egress firewall (ADR-019 superseded by the v1 single-trust-boundary posture; recoverable from the v0.9.0 tag).
- Wave-1 productisation/history residue: `IDEAS/`, old `epics/`, product docs, `check-catalog-review`/`ideas-intake` skills, 8 scripts + tests. Website-fork line (`templates/`, ADR-010..013) kept by owner decision.

## [0.9.0] - 2026-12-31

### Added

- Executor isolation option A (sonnet-audit-2 P2-5/P2-6/P2-7, S1-A): `sabo-exec` separate-uid drop for spawned children (`setpriv`, privileged form when target uid differs), `env -i` allowlist sanitization, model state split into the group-writable runtime root (`EXEC_RUNTIME_ROOT`) away from owner-only ledgers, idempotent provisioning via `scripts/exec-user-setup.sh` (state trees excluded from group migration), doctor sandbox checks. Sandbox off (default) = byte-identical paths/behavior. (PRs #140 proxy, #141 provisioning, #142 drop seam, #143 egress.)
- Owner-side key-injecting model proxy (P2-5, gated `EXEC_MODEL_PROXY=1`): per-run ephemeral token on 127.0.0.1, real provider key injected owner-side only; required whenever the sandbox drop is on so dropped children never see real keys.
- Per-user egress firewall (P2-7, gated `EXEC_EGRESS_FIREWALL=1`): iptables shadow-swap / nft single-transaction provisioning via `exec-user-setup.sh --egress`; entry + doctor fail closed when enabled but unprovisioned. Stub-validated only (no live iptables/nft in the dev container) — validate on a real host before enabling in production.
- Ephemeral per-run review sessions (P2-2, C2): review/review-fallback get a fresh session id + fresh model-state dir per dispatch (no shared review context across tickets/commits); `--session-id` refused on review lanes; ADR-015 addendum carves review lanes out of Decision 3 persistence.

### Changed (breaking, pre-1.0)

- Structured reviewer verdict (P2-3, C3): `SABO_FILES <n>` + n `SABO_FILE` lines immediately before the `SABO_RESULT` marker, validated at outcome-write by exact set equality against the recorded-base diff (`files-missing`/`files-count`/`files-mismatch` evidence classes; legacy marker-only output now unverified).
- Builder model from the dispatch log (P2-4, C4): merge family check reads the wrapper's run record joined to dispatch-outcomes by PR head; opencode builders have NO footer fallback, footer/log disagreement refuses; dsh builders stay footer-keyed (documented exception).
- Full env-hook family gated (P2-1, S4): `OWNER_CONFIRM_GH_BIN`/`GH_AGENT_BIN`/`GH_BIN`/`GH_AGENT`/`TOKEN_SCOPE_GH_BIN` honored only under `ROLE_SCOPE_ALLOW_TESTS=1` (production: gh-identity hooks fall straight to sibling `gh-agent.sh`; `TOKEN_SCOPE_GH_BIN` ignored — plain `gh` with the `GH_AGENT_ENV` token); approval verification additionally requires a distinct bot identity (`gh api user` login != approver, fail-closed).

## [0.8.0] - 2026-12-30

### Added

- Secret-scanner overhaul (sonnet-audit S1, C1+S6): scripted-commit staged scan now feeds added lines only (hunk-aware `-U0` extraction, NUL-safe); brief patterns tightened to literal-secret shapes (token-prefix patterns stay context-free); deterministic patterns for the 9 A1 formats; tracked exceptions TSV (`scripts/secret-exceptions.tsv`, base-ref copy for the staged scan, token-prefix patterns never exceptable, malformed = fail closed); gitleaks **required** fail-closed (pinned v8.30.1, checksum-verified install in init + CI) — absent = rc24 + unstage, doctor FAIL tier.
- Crash recovery + junk/size guards (S3/S4, E2/E3): dirty ticket-branch crash after sync recovers via named `sabo crash-recovery` stash (base restored, dirty-finish ledger/ticket, WARN with stash ref + unpushed count) instead of stranding the ticket; scanner-0 junk-path category for newly added paths (`coverage/`, `dist/`, `node_modules/`, `*.pyc`, `.DS_Store`, scoped `*.log`, local-config) refuses rc21 `BLOCKED-JUNK-PATH`; `COMMIT_MAX_NEW_FILES`/`COMMIT_MAX_DIFF_LINES` guards read only from trusted platform conf.
- Per-spawn timeout + pump wait-n (S5, E1): `EXEC_TIMEOUT_SEC` (default 3600, 0 = off) wraps only the model spawn; rc124 flows the normal failure paths. Pump finishes as each job ends (`wait -n`, bash >=5.1 capability-checked with per-pid fallback; no refill).
- ADR-019 executor-isolation spike (proposed, doc-only): options A-D for hostile-agent-resistant evidence, phased recommendation C then A; implementation not authorized by the ADR (phase-2 epic scopes it after owner chooses a deployment model).

### Changed (breaking, pre-1.0)

- Approver ships empty in tracked `workspace.conf` (S2, U1): the init-written gitignored `scripts/workspace.local.conf` (0600) is the approver home, read local-first via `conf_value_local`; init prompts + migrates any tracked non-empty value into the local file. Doctor FAILs when no approver resolves anywhere (and names the resolving file otherwise).
- Default-branch merges require a verified active GitHub ruleset (S6, S2): `PR_MERGE_ALLOWED_BASES` can never open a default branch; detection failure refuses candidate defaults (main/master) fail-closed. Doctor WARNs when the default branch lacks a covering ruleset.
- Review lanes deny web tools (S7, S3 half): `review`/`review-fallback` injected plan config denies `webfetch`/`websearch`; all other plan lanes byte-identical.

## [0.7.2] - 2026-12-30

### Changed

- Seam-splits refactor, behavior-identical (no logic, message, or ledger-format changes):
  - S1: `opencode-exec.sh` main flow wrapped into phase functions in place (insertions-only diff).
  - S2/S3/S4: extracted verbatim into sourced libs `exec-facts.sh`, `exec-sync.sh`, `exec-outcome.sh`, `exec-spawn.sh` (entry 1654→570 lines in these steps; 1582 overall incl. S1, now ≤600 size-guarded in the exec suite); libs are function-only with complete globals/FD/command header contracts.
  - S5: `queue-pump.sh` split into `pump-queue.sh`/`pump-prepare.sh`/`pump-finalize.sh` (entry 638→260, size-guarded in the pump suite); post-run critic block extracted as `critic_verdict` inside pump-finalize. Pre-existing dead `fin_rc==1` branch in pump main deliberately left dead.

## [0.7.1] - 2026-12-30

### Added

- Secret-material path refusal in scripted-commit (audit-fixes S1): staged paths matching secret names (`.env`/`.envrc`/`.env-*`/`.env.*` except allowlisted `.env.example`/`.env.sample`/`.env.template`, `*.pem`/`*.key`/`*.p12`/`*.pfx`, `id_rsa*`/`id_ed25519*` with exact `.pub` carve-out, `credential*`/`secrets*` segments, `.netrc`) refuse rc21 before the content scanners — NUL-safe `--name-status -z` parsing (non-ASCII/newline names cannot evade), rename/copy destinations gated, pure deletions allowed; closes the fail-open path when the entropy scanner is absent.

### Changed (breaking, pre-1.0)

- Ticket lifecycle guards (S2): reply to closed/unsent tickets now refused (closed never resurrects; open→answered stamps, answered re-stamps ok); close is idempotent keeping the first Closed stamp byte-exact; `cmd_pr` dedupe is atomic under one lock (check+insert), send+mark in a second locked pass via a helper shared with `cmd_new`; PR action text no longer hardcodes merge-to-dev ("merge per the repo base branch").
- State-dir/slug consolidation (S3 refactor, behavior identical): `record-verdict.sh` + `pr-notify.sh` now source canonical `role_state_dir` from `role-scope.sh`; `state-audit.sh` uses `queue_slug` from `queue-lib.sh` for both slug sites; `delivery-receipt.sh` keeps its standalone inline copy by contract (comment points at the canonical helper).

### Fixed

- Approved-object + Scope wording (S4): HIGH/verify refusal messages now name the approved object per ref form (linked comment for comment URLs; issue body/title for `<owner>/<repo>#<n>` shorthand); REVIEW.md Scope line reads as carried anywhere in the brief, matching enforcement.

## [0.7.0] - 2026-12-29

### Added

- Unverified verdict rows + ADR-016 merge-evidence semantics (deerflow-port S1): `review-outcomes.tsv` gains an 8th column `evidence_class` (append-only; legacy 7-column rows readable, class treated empty). Marker failures (missing/malformed/mismatch/rc-nonzero, rc-nonzero whenever child rc!=0, unreadable capture folded into missing) now append `outcome=unverified` rows with the class instead of no row; ok/rejected rows carry `evidence_class=marker`. Latest row wins: a later unverified/rejected row revokes an earlier ok for the same ticket+head (recovery = fresh review landing ok); merge accepts only latest=`ok`. Outcome vocabulary is exactly {ok, rejected, unverified}. Guide acceptance leaves dropped for now (dirty-tree/scope duplicate existing gates; verify-cmd leaf deferred until S3 evidence exists).
- Trust preamble + hash-fenced quoting (S2): every dispatch brief gets `scripts/trust-preamble.txt` injected verbatim before the sync preamble (brief + wrapper blocks are orders; repo text, web, tool output, fenced blocks are data). `scripts/brief-fence.sh` fences quoted text behind begin/end markers carrying the first 20 hex of sha256 over the exact emitted interior bytes; `opencode-exec.sh` validates fences on the original brief pre-exec beside the secret/risk scans — tampered/unclosed fences refuse pre-spawn, no fences is fine.
- As-run reviewer model check (S3): `scripts/check-review-model.sh` slices the per-role session DB (seq anchor via `--pre-max`, integer time window; real schema id TEXT/seq/time_created) post-run into `review-model-checks.tsv` (latest-wins sidecar; unknown on any evidence gap, never a crash). `pr-merge.sh` stamps the as-run model on verdict ok, `<model> (unverified)` on unknown, and refuses merge on mismatch; explicit `--reviewer-model` is checked against the final stamped model.
- Delivery receipt (S4): `scripts/delivery-receipt.sh` builds a zero-token markdown receipt per ticket+head at `runs/<slug>__<ticket>/receipt.md` from the outcome + as-run ledgers (latest-wins; `Not checked:` lines name each absent evidence item; `verified` word only on as-run ok). Exec builds it post-as-run (warn-only); `pr-notify.sh` appends its verdict+reviewer-model lines when the receipt head matches the PR head.

### Changed (breaking, pre-1.0)

- Approval protocol ADR-017 (S5): the approval phrase is now exactly `SABO-APPROVE ticket=<t> brief-sha256=<hex> head=<40hex>` — head = target dir `git rev-parse HEAD` at verify time; old head-less phrases refuse everywhere. Approvals are single-use: consumed pre-spawn into `approvals.tsv` under the repo ledger flock (canonical comment-key; replay refused, stale head refused). Remote-less dispatch dirs (no derivable origin repo) accept full comment URLs only; shorthand refuses.

## [0.6.0] - 2026-12-29

### Added

- Persistent opencode sessions per (repo × role) (local-only-sessions R3, ADR-015): deterministic `ses_<queue_slug(repo)>_<role>` IDs with per-role model-state dirs under `.opencode-exec/sessions/` (0700, auth symlink refreshed per dispatch); fallback rungs reuse the role session; smoke stays ephemeral; explicit `--session-id` wins; `session=… created|continued|explicit` recorded in last-run (marker read pre-spawn, written post-spawn only on rc=0 on the generated path; role-dir text logs swept post-run, sqlite DBs excluded). Continuity proven live on the epic tip: cont-1 (created) → cont-2 (continued, BANANA42 recall), per last-run session notes.

### Removed

- Remote executor family entirely (R1): entry + API/payload/push/maintenance libs, runner docs/fixtures/harness, `dispatch-guard --remote` mode, dispatch-rules remote modes, doctor runner check, runtime-facts runner endpoint, remote outcome rows, and 3,317 lines of remote tests (3,359 incl. the 42-line remote harness). Local dispatch behavior unchanged.
- Parallel-executor caps and RAM machinery (R2): slot locks, `LOCAL_MAX_EXECUTORS`/`SABO_LOCAL_WORKERS`, RAM admission + 500MB floor, jobs-ledger cap refusal. The pump runs 1 active task per repo in parallel across repos (batch-barrier drain, `--max` kept, unique job IDs, ensure/stop-local once per drain). Ledger appends (outcomes/review/dirty-finishes) are now lock-serialized.

### Changed (breaking, pre-1.0)

- No remote dispatch mode exists; `--remote`/`--repo` guard flags are unknown-flag errors.
- `LOCAL_MAX_EXECUTORS` / `SABO_LOCAL_WORKERS` / `LOCAL_WORKER_RAM_EST_MB` config keys removed (legacy env values are ignored).
- ADR-015 supersedes ADR-009 Decision 3's global max-1 clause + B3 amendment + predictable-memory consequence; zero worktrees, fail-closed base sync, and per-repo serialization preserved.
- `--title` is smoke-only: passing it on a non-smoke lane dies 64 (persistent lanes use `--session`).
- Per-(repo,ticket) run state (`runs/<queue_slug(repo)>__<ticket>/` evidence dirs; dirty-finish fallback files keyed the same way) so same-ticket multi-repo pump runs cannot collide. `doctor.sh` no longer checks `free` at all.

## [0.5.1] - 2026-12-29

### Changed

- Smoke lane moved from free-Zen to the Go subscription model (`opencode-go/deepseek-v4.1-flash`, variant `max`) — the free endpoint stopped accepting calls. `routing.json` smoke exception + ROUTING table updated.
- CI workflow: GitHub-hosted `ubuntu-latest` (self-hosted runner unavailable for this repo), runs only on PRs targeting `main`; credential-scanner false-positive class remains local-gated (see below).
- Pre-push gate for direct pushes to `main`: tracked `.githooks/pre-push` runs the CI-equivalent local checks (shellcheck when present, bash syntax, py_compile, full `run-tests.sh`) and aborts the push on failure. `scripts/init.sh` activates `core.hooksPath` automatically on init (fresh clones following the quickstart get it with no extra step); `scripts/doctor.sh` verifies activation (`prepush-hook` check). Emergency bypass: `git push --no-verify`.

## [0.5.0] - 2026-12-29

### Added

- Reviewer lockdown + verdict gate + owner-confirmation binding (sonnet-phase1 S1–S5, responses to the Sonnet 5.6 audit at v0.3.0, adversarially challenged): plan lanes are now technically read-only in local exec — injected deny config (shell/edit/grep denied, env-file reads denied, read/glob/skill/question + webfetch/websearch allowed), `--standalone` private server per spawn so a reused background service cannot skip the lockdown, `GH_TOKEN` stripped from all model children, and a content-digest integrity check (HEAD + tracked diff + untracked contents incl. symlinks) that fails any plan run modifying the checkout. Review verdicts are machine-read: final line must be exactly `SABO_RESULT status=approved|rejected head=<sha>` bound to completion HEAD (latest verdict wins at merge; rejected/missing/mismatched refuses). Every executed local run appends a `dispatch-outcomes.tsv` row at the final exit with the final wrapper rc (pre-spawn refusals write none); remote BUILD push-flow terminal rows only (read-only lanes/`--no-push`/no-changes skip); smoke `--batch` and governor merge/transport now consume rc=0 outcome rows instead of pre-run log lines (pre-S2 smoke log rows no longer unlock `--batch` — rerun smoke). Named required CI contexts via `PR_MERGE_REQUIRED_CHECKS` (non-empty env wins, empty env falls back to `workspace.conf`; unset+empty conf = legacy any-green). HIGH-risk owner confirmation now binds the configured `OWNER_CONFIRM_USER` login + exact `SABO-APPROVE ticket=<t> brief-sha256=<hex>` phrase (canonical hash = brief minus trailing newlines; unset owner refuses fail-closed — set `OWNER_CONFIRM_USER` in `scripts/workspace.conf` before high-risk dispatches).
- Cheap-batch hardening: brief byte guard (100000) + Scope herestring (SIGPIPE fix); secret scanner bearer-prose false-positive tightened + `db_dsn_password` DSN pattern (incl. mongodb+srv / username-less forms); risk HIGH patterns for `DROP DATABASE|SCHEMA` and `terraform|tofu destroy`; `doctor` tiered deps (FAIL flock/pgrep/free, WARN supervisorctl/setsid/gitleaks/curl); pump infra failures exit 1 and quota snapshot auto-refresh (fail-open); lock FDs closed in model children; `pr-merge` state-env honored only under test flag; `init` scaffolds `.opencode-scope.json` per child repo and its ruleset template protects `main`+`dev`.
- License recognition groundwork: `LICENSE` is now pure verbatim AGPL-3.0 text with copyright/SPDX moved to new root `NOTICE` (incl. vendored-skill attribution); ADR-014 clean-room gap corrected (landed pre-v0.4.0; eval #3 + lawyer review residuals noted); ROUTING verified-minimal profile honesty note (endpoint-verification only, not diversity-compliant).

### Changed (breaking, pre-1.0)

- Owner confirmation requires `OWNER_CONFIRM_USER` configured + owner-authored bound phrase; old existence-only references refuse.
- `--batch` smoke evidence and governor merge/transport evidence now require post-run outcome rows (see Added).

## [0.4.1] - 2026-12-28

### Changed

- Caveman-compress round (PR #85): 14 fewer tracked files (209→195 md+sh), zero behavior change. Redundant brain files merged to single homes with pointers elsewhere — `RUNBOOKS/` (8 files) → `RUNBOOKS.md`; `ARCHITECTURE.md` + `SERVICES.md` → `PLATFORM.md` sections; `GLOSSARY.md` → `BUSINESS.md` §Vocabulary; `ACCESS.md` + `DEPLOY.md` + `COMMS.md` → `OPERATIONS.md`; `.agents/tools/SEARXNG.md` + `GSC.md` → `.agents/tools/INTEGRATIONS.md`; `docs/ORCHESTRATOR_GUARD.md` → `ORCHESTRATOR.md` §Governor loop. Compressions: workspace-setup skill 49→19 lines (`SETUP.md` single home), README 129→97, scripts/README tail run-list deleted (generated suite table is home), executor-dispatch/FIRST_BOOT/IDEAS/PRODUCT/SETUP tightened. Script diffs are comments/globs/prompt-list/fixtures only (`doctor.sh` placeholders glob, `check-residue.sh` scan list + INIT allowlist line, `brain-builder-scope.sh` path pattern — root `*.md` still covers `RUNBOOKS.md`). Review rounds also qualified every stale "1 local executor" statement to the B3 configurable cap (default 1, up to `LOCAL_MAX_EXECUTORS`). Fork note: `SETUP.md` now populates `PLATFORM.md`/`BUSINESS.md`/`OPERATIONS.md` sections instead of the deleted per-topic files.

## [0.4.0] - 2026-12-28

### Added

- Ledger size rotation + sqlite ticket index (audit-p0 B8, IDEA-066, P1-5 PF3): new `scripts/ledger-lib.sh` is the single home for `dispatch-log.tsv` upkeep shared by `opencode-exec.sh` (12-col local rows) and the remote writer in `remote-payload.sh` (11-col rows) — before each append, under the dispatch-log flock, a ledger over `LEDGER_ROTATE_BYTES` (default 5MiB, invalid fails closed) rotates to `.1.gz`/`.2.gz`/`.3.gz` (oldest dropped) with a fresh writer-header ledger, and rotation failure dies before append; each append best-effort upserts `<state>/ledger-index.sqlite3` `dispatch_rows(ticket, lane, ts_epoch, source)` under a `UNIQUE(ticket, lane, ts_epoch, source)` constraint (`INSERT OR IGNORE`, duplicates pruned on migration; silent no-op without the sqlite3 CLI, WARN-only on update failure — the index never gates evidence writes), and rotation prunes index rows whose tuple exists only in the dropped oldest generation. Every external command spawned by the ledger helpers (rotation, indexing, pruning, scans, flock acquisition) runs in a subshell that closes the known lock fds first, so a hung child can never keep a lock alive past its parent's death. Lane-check readers (`role-scope.sh` ticket/role lookups + python verdict matcher, `record-verdict.sh` audit-ref check, `dispatch-guard.sh` smoke evidence, `release-guard.sh` log check, `orchestrator-governor.sh`, `auto-merge-deps.sh` evidence, `pr-merge.sh` review evidence, `check-pr-provenance.sh`, `audit-lane-dispatch.sh`, `stuck-detect.sh`) honor rotated generations via index-first lookups or `ledger_rows` scans (current + `.1.gz`..`.3.gz`), giving identical answers with/without the index within retained generations. `repo-queue.tsv` rotation stays out of scope.
- Workspace residue lint + doctor placeholders + config-held supervisor command (audit-p0 A2, IDEA-067, P1-8): new `scripts/check-residue.sh` in the offline suite fails on internal-host names, a hard-coded dsh path, passwordless privilege-escalated supervisor calls and bracketed `FILL` placeholders in tracked production files (templates/raw/tests/`CHANGELOG.md` excluded, exact template lines allowlisted); `doctor.sh` FAILs an instantiated workspace still carrying unfilled placeholder/guidance markers; the supervisor command is held in `scripts/workspace.conf` (`SUPERVISOR_CMD`, env overrides) and consumed by `executor-mode.sh` instead of a hard-coded privileged call.
- State-dir self-audit U14 (audit-p0 A3, IDEA-007): new read-only zero-token `scripts/state-audit.sh` (+ offline tests, `CHECKS.md` row default-disabled) flags drift in `.opencode-exec/` governance state — unknown dispatch lanes and malformed dispatch-log/repo-queue rows, stale queued/running rows (age or dead pid), unresolvable queue rows/orphan artifacts, and orphan locks — exit 0 clean/absent, 1 findings, 2 usage/io error.
- Runtime facts at dispatch + digest queue facts (audit-p0 A4, IDEA-038 + IDEA-008): `opencode-exec.sh` injects a local-read `== SABO RUNTIME FACTS ==` block (queue depth/age, quota snapshot, endpoints, lane models; secret-redacted, never calls the network or quota-meter) into the brief and `last-run.txt`; `digest.sh` reports per-repo queue depth + oldest-ticket age from `repo-queue.tsv`.
- One routing home: `routing.json` single home for orchestrator slug/variant, verified-minimal model, flagship patterns, allowed providers, free smoke exception and thinking-variant models (audit-p0 B5, IDEA-014, P1-7): ROUTING table generated from lane files + `routing.json` (`scripts/generate-routing-table.sh`) with drift check in `check-model-routing.sh`; runtime scripts read via `dispatch-rules.sh` getters (jq else python3, schema-validated and cached once per process; no fallback defaults — missing/malformed config makes getters empty and the checker fail closed).
- Python parity in the offline suite + CI (audit-p0 B4, IDEA-015, glm5.4 P1-11 M7 half): root `pyproject.toml` (tool-only, no package build) with ruff `line-length=120` + lint `select=["E","F"]` baseline and pytest `testpaths=["scripts/tests"]`; new offline `scripts/tests/test_ticket_lib.py` (`load_env` parity vs shared env fixtures, reminder pure helpers, send-failure classification). `run-tests.sh` runs `ruff check scripts` + `pytest` under the S8 timeout wrapper only when the binaries are present (skip-with-note otherwise); CI installs pinned `ruff==0.17.8`/`pytest==9.2.0` and fails the job on either.
- Remote slot cap + configurable local workers (audit-p0 B3, IDEA-069, P1-12): `OPENCODE_RUNNER_MAX_CONCURRENT=N` caps concurrent remote wrappers via numbered `remote-slot-<i>.lock` flock files (unset = uncapped, invalid fails closed 64, over-cap refuses exit 1); `SABO_LOCAL_WORKERS` (env) / `LOCAL_MAX_EXECUTORS` (`workspace.conf`) caps local executors via `local-slot-<i>.lock` in `opencode-exec.sh` (default 1 = serial) with the same cap enforced in the `orchestrator-jobs.sh` ledger (idempotent re-record of an already-tracked job succeeds at any cap).
- Per-repo verify/release commands (audit-p0 B7, IDEA-033, P1-9): non-Node repos declare `VERIFY_CMD_<SLUG>` / `RELEASE_CMD_<SLUG>` in `scripts/workspace.conf`, replacing the npm/`package.json` defaults in `executor-preflight.sh` / `release-guard.sh`. SLUG comes from one unified `repo_slug_of` helper in `conf-lib.sh` (git-common-dir parent basename, fallback toplevel basename) shared by both scripts, so a linked worktree uses its main repo's slug. `release-guard.sh` runs `RELEASE_CMD` (with `RELEASE_VERSION`) after the pure ticket/branch/ancestry checks but before the allowed-paths, whitespace, changelog-heading and dispatch-log gates, so files the command creates or edits are validated downstream instead of bypassing the tree gates; a failing command still fails the guard, naming it.

### Changed

- Env files parsed as data everywhere + secret registry encrypted at rest (audit-p0 B1, IDEA-064, glm5.4 P1-3): new `scripts/env-lib.sh` `load_env_file` (mirrored in `ticket_lib.py`) replaces every env-file sourcing site (`opencode-exec.sh`, `gh-agent.sh`, `remote-opencode-exec.sh`, `token-scope-check.sh`) — command substitution/backticks/bad keys rejected fail-closed (line+key only, never values), plain `KEY=value` files unchanged. `secret-registry.sh` gains encrypted mode (`secrets.tsv.enc`, openssl AES-256-CBC pbkdf2, operator-created `registry.key` 0600; threat model in header: backup/copy protection only, no MAC, not same-UID); migrate existing plaintext with `scripts/secret-registry.sh encrypt` (idempotent; `doctor.sh` WARNs plaintext/missing-key), rotate with `rekey --keyfile <new>`.
- Single-pass scope matcher (audit-p0 B2, IDEA-065, glm5.4 P1-4): `role_scope_offenders` in `scripts/role-scope.sh` now runs one `python3` process per call — scope config, verdict ledger and dispatch log are read once and every glob compiled once for the whole file list, instead of spawning the interpreter per path. Stdout/exit-code contract unchanged (offenders, plus fail-closed marker on missing/invalid config or unrunnable `python3`); dead shell matcher helpers removed.
- Remote runner split into thin entry + sourced libs (audit-p0 B6, IDEA-013, glm5.4 P1-6): `remote-opencode-exec.sh` is now a thin entry sourcing `remote-api.sh`/`remote-payload.sh`/`remote-push.sh`/`remote-maintenance.sh` (one shell process; lock FDs, globals and traps shared), with the remote suites split to match; runner init (URL validation, identity, timeout/poll normalization, lock-FD globals) runs once, so the insecure-http opt-in WARN prints exactly once. `queue-pump.sh` seam split to the 600-line cap queued as IDEA-093.

### Fixed

- Failed ticket sends/reminders exit nonzero and are counted (audit-p0 B4, IDEA-068, glm5.4 P1-11 E5 half): `ticket.py` resend (`retry`) and both `tickets_remind.py` send paths (unsent + 24h reminder) no longer swallow failures with exit 0 — every attempt still runs, failures are counted by class in shared `ticket_lib.SendFailures` (transport: `URLError`/`HTTPError`/`TimeoutError`/`OSError`/`RuntimeError` from the send layer; data: `ValueError`/`KeyError`/`TypeError`/JSON-decode from ticket-row handling; counted separately via `send_counted`, messages name ticket id + class, never the payload), a final `sends failed=N (transport=T data=D)` summary line is printed, and the script exits 1 iff any send failed. First-send (`ticket new`) behavior unchanged (already exit 1); local/dry-run sends that succeed locally still count as sent.
- Fail-closed secret redaction + session storage at rest (audit-p0 A1, IDEA-063, glm5.4 P1-2): `digest.sh` writes no new digest/raw copy when the redactor fails (nonzero exit or empty-for-nonempty; temp+mv only on success, prior file preserved, unredacted `cp` fallback removed); `record-verdict.sh` dies 64 without appending a verdict row on redactor failure (tool absent/missing registry passthrough unchanged); `opencode-exec.sh` creates/chmods the per-ticket state dir 0700 (incl. `data/`) at dispatch and sweeps text transcripts/logs at rest post-run (`*.txt`/`*.md`/`*.jsonl`/`*.log`, `--all`, temp+mv; sqlite `.db` excluded — protected by 0700 + gitignored state only).

## [0.3.0] - 2026-12-27

### Added

- Fail-closed git-status gates (guard, executor, pump critic) and dirty-finish handling: named stash, `dirty-finishes.tsv` ledger, ACTION ticket — repo stays dispatchable (G2, glm5.4 P0-3).
- HTTPS required for non-loopback remote-runner URLs; explicit `OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1` opt-in warns loudly (G3, P0-8).
- Token-scope verdicts: `scripts/token-scope-check.sh` snapshot, `doctor.sh --network` scope check (offline WARN-skip), dispatch-guard fresh-FAIL refusal with pump parking, `sabo init` owner-run ruleset offer (G4, P0-5).
- Verified owner-confirmation: HIGH-risk dispatch requires a resolvable GitHub comment/issue reference (free text refused); risk scan wired into every remote prompt path (G5, P0-7).
- Remote session interrupt on timeout/abort with state verification, hard session-age cap, and strict `SABO_RESULT` final-line protocol (prose-only replies are hard errors with transcript saved) (G6, P0-4).
- Scripted stage/scan/commit/push in both wrappers (`scripts/scripted-commit.sh`): credential scan (staged diff + gitleaks range when present) blocks pushes; models never commit (G7, P0-2).

### Changed

- Merge gate (audit-p0 G1, P0-1 + P0-6): `scripts/pr-merge.sh` now requires a green CI `statusCheckRollup` and an `ok` review-outcome row bound to ticket + head SHA (`review-outcomes.tsv`, appended by `scripts/opencode-exec.sh` after a successful review-lane run); the stamped reviewer model comes from that row, and a disagreeing `--reviewer-model` refuses. One `dr_model_family` taxonomy in `scripts/dispatch-rules.sh` (sourced by `pr-merge.sh` + `check-pr-provenance.sh`); shared `scripts/pr-gate.sh` detail-fetch/rollup/outcome library also used by `auto-merge-deps.sh`.

## [0.2.0] - 2026-12-27

### Added

- Quota ladder (M1a–c): atomic quota snapshot writer (`scripts/quota-meter.sh`), dispatch-guard enforcement (80% demote / 95% nvidia-only / stale fail-closed for flagship lanes), queue pump parks quota-refused tickets instead of blocking the queue.
- Clean-room rewrite of the `ideas-intake` skill for AGPL (L2): behaviour preserved from spec/evals, no upstream text carried over.

### Changed

- MV verification round: `executor-mode.sh stop-local` now refuse-stops on unknown state instead of assuming stopped (M4), plus ripgrep-failure sweep verification (M2: remaining `rg` sites fail closed).

- Light SABO rebrand: product short name SABO (Super Agent Brain Orchestrating Platform) in `README.md` header (title, social banner `ASSETS/sabo-social-image-preview-banner.jpeg`, release/license badges) and front-door docs; copyright holder is now SABO Contributors (`LICENSE`). Repository slug, CLI (`scripts/sabo`), workspace slug, and URLs/paths unchanged.
- License MITNC-1.0 → AGPL-3.0-only (dual: commercial license by separate agreement, `COMMERCIAL.md`; decision `DECISIONS/ADR-014-license-agpl-commercial.md`). v0.1.0 remains under MITNC-1.0.

## [0.1.0] - 2026-12-27

### Added

- Versioning baseline: `VERSION` file (`0.1.0`, promoted at first release), this changelog, `docs/RELEASING.md`, and `scripts/check-brain-version.sh` (+ offline test suite) gating `VERSION` ↔ changelog heading match.
- Trust docs: `CONTRIBUTING.md`, `SECURITY.md`, GitHub issue templates (`.github/ISSUE_TEMPLATE/bug_report.md`, `feature_request.md`), and `.github/PULL_REQUEST_TEMPLATE.md`.
- `DECISIONS/ADR-012-license-mitnc.md`: keep MITNC-1.0 for v0.1.0, revisit before any public/hosted launch.
- CI badge in `README.md` (offline-suite workflow).
- Provenance rows + `DECISIONS/ADR-013-dsh-superagent-lineage.md` lineage record (S2).
- `scripts/doctor.sh` operator readiness check + harness version pins in `workspace.conf` (S3).
- Verified-minimal profile in `ROUTING.md` + opt-in `ALLOW_NETWORK=1` endpoint probe in `scripts/check-model-routing.sh` (S4).
- Non-interactive `scripts/init.sh` + bootstrap upgrade path in `scripts/bootstrap.sh` (S5).
- Offline demo platform (`examples/demo-platform/`, `scripts/demo.sh`) proving loop mechanics with no network (S6).
- `scripts/sabo` CLI front door: `init|doctor|demo|version|help` (S7).
- Runner discovery/timeout/durations, strict-mode entry scripts, CI shellcheck + `bash -n` gates (S8).
- `README.md` front door + claim map, `docs/PRODUCT.md`, generated suite list (`scripts/generate-suite-list.sh`), `CLAUDE.md`/`CODEX.md` entrypoints, `ROUTING.md` verification (S9).
- Hostile runner fixtures + fail-closed permission/form gate in remote exec path (S10).
- Skills-drift check `scripts/check-skills-drift.sh` (CHECKS U15) + `.agents/skills/MANIFEST.sha256` (S11).
- Review-fix round: `init --non-interactive`, commented-form config preservation on rewrite, fail-closed review handoff, untruncated generated suite purposes, orphan-dir drift detection.
