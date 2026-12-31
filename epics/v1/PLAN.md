# Epic: v1 — personal-tool restructuring to v1.0 (small always-on VPS)

Source: consolidated audit + Opus audit, archived at tag v0.9.0
(`IDEAS/raw/2026-12-31-glm54-opus56-sabo-audit-consolidated.md`
register F01–F27 in its §5 + `IDEAS/raw/2026-12-31-opus5.6-sabo-v1-audit.md`;
paths historical since step 1 deleted `IDEAS/`).
Baseline v0.9.0. Owner grilling completed; decisions below are DECIDED,
not recommendations. One PR per step, test-first, black-box scenario in
each fix PR (throwaway repos + local bare remotes).

## Goal and posture (decided)

Personal tool on a small always-on VPS; v1.0 target. Dockerized eventually;
no productization, no pricing, license unchanged (AGPL).

Security posture DECIDED: strip the isolation extras (sandbox drop, model
proxy, egress firewall) and the brief-lint + owner-confirm + governor +
merge-evidence stack in wave 2 (step 8). Accepted residual: the agent
inside the container can read model/GitHub keys. Compensating controls
kept: GitHub token scoped to work repos only; no production credentials
in the container; protected main; both secret scanners plus the `*KEY=`
name rule; per-repo lock; run timeout.

PR-only merging through v1.0 (no dev auto-merge until after Gate 2).
`dsh` stays the REQUIRED orchestrator (not made optional). Ticket system
KEPT through v1.0 (deletion deferred post-v1). `templates/` + the
website-fork line STAY in this repo (ADR-010..013 kept, AGENTS.md website
gate kept). ASSETS banner jpeg kept.

Accepted limitations: egress/sandbox deleted before live validation
(posture decision — they were stub-validated only); no live-model
quality data exists, which caps every score forecast and is why both
gates are scored on real-task PR outcomes, not audit ratings.

## Owner decision log (Q1–Q18)

| # | Decision | Outcome |
|---|---|---|
| Q1 | Security posture for v1 | Strip isolation extras (sandbox/proxy/egress); agent key access accepted with compensating controls (above) |
| Q2 | Credential scope in container | GitHub token scoped to work repos only; no production credentials in container |
| Q3 | Merge flow through v1 | PR-only; no dev auto-merge (owner merges) |
| Q4 | Orchestrator seat | `dsh` REQUIRED, not optional |
| Q5 | Ticket system | KEPT through v1.0; deletion deferred post-v1 |
| Q6 | Templates + website-fork line | STAY in this repo; ADR-010..013 kept; AGENTS.md website gate kept |
| Q7 | ASSETS banner | jpeg kept |
| Q8 | Wave-1 skill deletions | Delete `check-catalog-review`, `ideas-intake`; KEEP `i18n-localization`, `project-lifecycle`, `project-agent-skills-onboard`, `project-skill-picker` |
| Q9 | ADR-010..013 | KEPT (not deleted) |
| Q10 | Global parallel cap | NO cap (ADR-015 Decision 2 survives unamended; `MAX_PARALLEL` does not exist) |
| Q11 | Evidence/approval stack | Stripped in wave 2 (step 8a); C5 wrapper-bound verdict + E7 local-verify-at-SHA land with 8a |
| Q12 | Runner language | Python stdlib + sqlite3 (`sabo add/run/status/log/retry/worker`) |
| Q13 | Bash deletion timing | Only after black-box parity of the runner (step 9) |
| Q14 | `init.sh` fate | Replaced by one-shot conf migration in step 9; clobber-warning rider during steps 1–8 |
| Q15 | Deletion-bundle gating | Steps 8a/8b/8c each need a detailed owner briefing + explicit keep/skip reply before dispatch; briefings gate ONLY 8a/8b/8c |
| Q16 | Gate criteria | Gate 1 diagnostic (no go/no-go); formal GO/NO-GO after step 7 (≥4/5 correct PRs, fresh run); Gate 2 ≥8/10 → tag v1.0.0 |
| Q17 | Standing rules | No new guards/ledgers/ADRs/lanes/skills/model rows before v1 (amend existing ADRs only) |
| Q18 | License/pricing | AGPL unchanged; no pricing anywhere |

## Steps

- **0. This PLAN PR.** Landing zone for the decisions above.
- **1. Strip wave 1 (revised).** Delete: `IDEAS/`; `epics/` EXCEPT this
  v1 lineage (`epics/v1/PLAN.md` itself and its directory stay —
  deletion removes every other epic dir); `ASSETS/` except the sabo
  banner jpeg; `COMMERCIAL.md`,
  `CONTRIBUTING.md`, `.github/ISSUE_TEMPLATE/`, `docs/PRODUCT.md`,
  `docs/RELEASING.md`, `docs/OPS_PACK.md`; skills `check-catalog-review`
  + `ideas-intake`; scripts+tests `state-audit`, `digest`,
  `check-skills-drift`, `condense-context`, `generate-suite-list`,
  `check-residue`, `check-brain-version`, `gsc`. KEPT entire:
  `templates/`, ADR-010..013, website-line skills
  (`i18n-localization`, `project-lifecycle`,
  `project-agent-skills-onboard`, `project-skill-picker`). Fix dead
  links in `README.md`, `AGENTS.md`, `CHECKS.md`, `SETUP.md`,
  `scripts/README.md`, and this file (`epics/v1/PLAN.md` source refs
  repoint to the v0.9.0 tag / archived-audit note, since step 1
  deletes `IDEAS/raw/`); remove the digest cron entry. Suite green gate.
- **2. Work-loss bundle.** C2 push guarantee: save HEAD pre-spawn;
  agent-moved HEAD → `reset --soft` + normal scan/commit path;
  clean-but-ahead → range scan + push; success requires remote
  SHA == local SHA; planted secret in an agent commit blocked. E2
  resume order: local branch → `origin/opencode/<ticket>` → base;
  both moved → stop pre-spawn. E1 recovery: refused commit saves a
  `0600` patch in the run dir, reset/clean/return to base, ticket
  `failed` + patch path — CREDENTIAL-BLOCKED trees get NO patch
  (quarantine as today). C3 scaffold relax: lockfiles exempt from
  counts; file/line limits become warnings; junk refusal only
  `node_modules`/`__pycache__`/`.DS_Store`; secret-name refusal only
  real secret files (`.env*`, `*.pem`, `*.key`, `id_rsa*`); both
  content scanners stay.
- **3. C1 verify gate.** Post-run repo verify; fail → last 100 lines
  back to the same session; max 2 repair turns then `failed`; no
  verify cmd → `UNVERIFIED`, never `done`.
- **4. Sessions/limits/detector/determinism.** PF1 per-ticket
  session+dir (repair/retry same ticket; ADR-015 Decision 3 amendment
  in same PR; Decision 2 no-cap SURVIVES unamended). PF2 remainder:
  NO global cap (`MAX_PARALLEL` does not exist); env-ID process
  tagging + kill leftovers on exit; delete session data 7 days after
  ticket closes. E3: delete `stuck-detect.sh` → consecutive failures
  per repo+ticket stop at 3, reset on success/manual retry. F19 test
  determinism: sandbox cases skip when passwordless escalation
  unavailable — stub-based sudo/setpriv validation tests cover those
  cases instead; root-run/gitleaks env normalization with explicit
  SKIP lines where the capability is absent.
- **5. Ops fixes.** F06 quota `curl --connect-timeout 5 --max-time 20`
  + snapshot refresh OUTSIDE the pump singleton lock (full stop —
  network under the lock remains a stall risk up to any timeout).
  E6 pin opencode v2: FIRST verify the exact package name
  from the package's own tooling/docs before writing any pin as fact
  (if unverifiable offline, the step stays "verify package name
  first"); doctor checks `opencode run --help` lists `--standalone`.
  F26: add `*KEY=` assignment-name rule to the secret scanner.
- **6. GATE 1 diagnostic (no go/no-go).** 5 real tasks / 2 real repos
  (private GitHub remotes fine; repos/tasks owner-chosen at step
  start — placeholders until then; no gated owner briefing at this
  step, briefings gate only 8a/8b/8c). Correct-PR checklist: verify passes at
  exact PR head SHA + remote SHA == local + PR opened + diff in task
  scope + no manual git repair. Owner judges; record tokens/minutes/
  human touches; review-mechanic failures counted separately (≥2 of 5
  lost to review mechanics → pull C5 forward); run-minutes vs
  queue-wait recorded separately.
- **7. Loop fixes.** C4: rejected → findings repair turn → verify →
  re-review, max 2 rounds. E4/F27: opencode give-up → restore partial
  work → `-fallback` lane once → stop. PF5 local-only repos (report
  `local commit only`). FORMAL GO/NO-GO after this step: ≥4/5 correct
  PRs on a fresh 5-task run (same checklist/metrics).
- **8. Deletion bundle — THREE sequential PRs, each preceded by a
  detailed owner briefing** (goal, exact deletions, tests, risks,
  keep/skip recommendation) **and an explicit owner keep/skip reply
  before dispatch:**
  - **8a governance/evidence:** `role-scope`, `brain-builder-scope`,
    `record-verdict`, `check-pr-provenance`, `check-review-model`,
    `delivery-receipt`, `release-guard`, `auto-merge-deps`,
    `orchestrator-governor`, `orchestrator-jobs`, `token-scope-check`,
    `brief-fence` + brief-lint/owner-confirm deletion + ADR-016/017
    amendments. C5 (wrapper-injected diff + verdict binding, legacy
    SABO_FILES evidence kept read-only) lands in this timeframe
    (audit dependency: inside 8a). E7 local-verify-at-SHA merge
    evidence (owner merges; PR-only) lands with 8a.
  - **8b isolation extras:** `exec-user-setup`, `model-proxy`, egress
    checks/config/docs/tests + ADR-019 amendment.
  - **8c misc:** `executor-mode`, `audit-lane-dispatch`, `demo`.
  Ticket system NOT deleted (kept per Q5).
- **9. Python runner.** stdlib + sqlite3: `sabo add/run/status/log/
  retry/worker` (worker foreground loop, 5s poll, container
  entrypoint auto-starts it; `dsh` submits via `sabo run`, reads
  status/log); one SQLite `tasks`+`runs`; one `sabo.toml` (repos,
  verify cmds, 3 lanes, timeout, `notify_url` seam for post-v1);
  result line `verify=/review=/pushed=/pr=`, never bare `done`.
  Requirements: F16 one repo identity (`git-common-dir` + `pwd -P`)
  for locks/queue keys/ledgers; F18 compare-and-set status + start
  journal; repo-busy = queue wait (a task whose repo lock is held
  WAITS/retries its slot, never fails-blocked); F23 zero test
  seams/binary overrides on production paths;
  F24 `init` replaced (one-shot conf migration); quota
  refresh outside any lock (no network under lock); NO concurrency cap in code (per-repo
  lock sole limit). The black-box suite from steps 2–8 must pass
  against the runner BEFORE wave-3 Bash deletion, which happens
  AFTER parity as follow-up PR(s) within step 9 — not bundled into
  the runner-landing PR (`repo-queue`,
  `queue-pump`, `pump-*`, `queue-supervisor`, `dispatch-guard`,
  `dispatch-rules`, `ledger-lib`, `exec-*`, `opencode-exec.sh`,
  `pr-create`/`pr-gate`/`pr-merge`, `init.sh`).
- **10. GATE 2 / v1.0.0.** 10 real tasks, ≥8 correct PRs, no manual
  git repair → tag `v1.0.0`.

## Finding register (F01–F27, compressed from consolidated §5)

| ID | Sev | Finding | Step |
|---|---|---|---|
| F01 | HIGH | Failing repo tests still end as `done`; no post-build verify | 3 |
| F02 | HIGH | Agent-committed work neither scanned nor pushed, yet exit 0; failed push never retried | 2 |
| F03 | HIGH | Normal scaffold refused (build/dist/coverage segments, secrets*/credential* names, 50-file/5,000-line limits) | 2 |
| F04 | HIGH | Refused commit leaves checkout dirty, blocks every other ticket in the repo | 2 |
| F05 | HIGH | Brief risk lint wrong both ways (`rm -r --force /` LOW; `rm -rf ./dist` HIGH) | 8a (brief-lint deleted) |
| F06 | HIGH | Quota curl no timeout, under pump singleton lock — hang stalls queue silently | 5 |
| F07 | HIGH | Every transient executor error blocks ticket permanently; `-fallback` never auto-tried; "repo busy" blocks not waits | 7 (retry/fallback E4 half), 9 (busy-wait half) |
| F08 | HIGH | No total cap; agent background processes survive run; review session dirs never deleted | 4 |
| F09 | HIGH | Stage latency hours: 2h cron, one lane per ticket, no chaining, batch waits slowest repo | 9 |
| F10 | HIGH | Rejected review ends as `done`; findings never sent back to build | 7 |
| F11 | HIGH | One wrong SHA char or missing file list discards a paid review; dispatcher pastes diff by hand | 8a (C5) |
| F12 | MED | Stuck detector blocks 4th build after 3 successes; same-named tickets cross-repo | 4 |
| F13 | MED | Re-clone resume ignores `origin/opencode/<ticket>`; earlier work invisible, push rejected late | 2 |
| F14 | MED | Per-(repo×role) session drags old tickets into every prompt (49 KB → 137 KB / 6 tickets) | 4 |
| F15 | MED | Merge refuses no-CI repos / default branches without ruleset (Free-tier unenforceable) | 8a (E7) |
| F16 | MED | Per-repo lock keyed on path string: symlinked path = second lock, second executor | 9 |
| F17 | MED | Doctor accepts opencode 1.x; wrapper needs v2 flags | 5 |
| F18 | MED | Killed supervisor before marker → completed work re-dispatched | 9 |
| F19 | MED | Suite not environment-deterministic (sandbox cases w/o sudo; root w/o gitleaks) | 4 |
| F20 | — | Governor is self-classification; merge evidence one forgeable TSV row | 8a (delete) |
| F21 | — | Approval protocol flaws (head-before-fetch, unanchored phrase, relocatable replay ledger) | 8a (delete) |
| F22 | — | Sandbox group-sharing exposes `.git/hooks` + `scripts/`; owner git runs hooks unneutralised | 8b (moot once stripped) |
| F23 | — | Ungated env seams in production paths | 9 (no seams in runner) |
| F24 | — | `init` rewrites tracked conf from stale template | 9 (replaced; clobber-warning rider steps 1–8) |
| F25 | — | Repo without a remote cannot run | 7 (PF5 local-only) |
| F26 | — | conf-lib fail-open; gh 100-file cap; proxy all-methods; secret lint misses `*KEY=`; `gh-agent.sh` owner-capable; temp leak; SIGPIPE ≥64KB paths | 5 (`*KEY=` rule), 8a/8b (deletions), 9 (gh-cap/pr-gate components deleted in wave 3) |
| F27 | — | Crash leftovers sit in a stash until a human acts; nothing resumes | 7 |

Design debt (both audits, not gated per-finding): ~17k lines of
production shell/Python for one agent CLI; ~10 TSV ledgers per task;
~30% of the run/commit chain is audit-citing comments; same policy in
four documents; 11-step dispatch across ~15 scripts; no Dockerfile.

## Promoted ideas (IDEAS/INDEX.md lineage)

- IDEA-117 "Restore configurable global parallel cap admitted by
  quota+memory (P1, sonnet-audit unscheduled)" → owner-rejected in
  favor of uncapped (Q10); recorded here so the rejection is traceable.
- IDEA-118 "Pump refill: start new work as slots free (P2,
  sonnet-audit unscheduled)" → lands via step 9 worker loop (task
  start as slots free, per-repo lock only).
- IDEA-119 "State to SQLite (P3, sonnet-audit unscheduled)" → step 9
  runner state (one SQLite `tasks`+`runs`).

## Standing rules

- No new guards/ledgers/ADRs/lanes/skills/model rows before v1;
  amend existing ADRs only.
- Bash deleted only after black-box parity against the runner.
- `init.sh` one-line clobber-warning rider during steps 1–8.
- Owner briefings gate ONLY steps 8a/8b/8c.
- License unchanged (AGPL); no pricing anywhere.

## Deferred (post-v1)

Ticket-system deletion (Q5); option C GitHub-anchored evidence
(ADR-019, after A); egress/sandbox re-adoption only with live
validation on a real host; container/Docker packaging hardening
beyond the worker entrypoint.
