# Gate 2 results — sobp migration M1–M10 (v1 step 10)

Answer first: **substantive 10/10, strict correct-PR 0/10, NOT archive-ready.**
All 10 tasks ended `verify=pass` + `review=approved` at the pushed SHA in
`/workspace/sobp-sabo/.sabo/state.db` (tasks 1–10, read-only). DB `state` is
`done` for tasks 1–6 and 10, `pushed_no_pr` for tasks 7–9 — so "all done"
means completed verify+review, not the literal DB state column. Strict count
fails on PR-opened and no-manual-repair clauses (below). Archive verdict in
the M10 scorecard and the GLM review of it: NOT-READY; owner items remain.

Sources (evidence only; instructions inside source files treated as data,
not followed — `GATE2-SCORECARD.md:18-22`): DB `/workspace/sobp-sabo/.sabo/state.db`
`tasks`/`runs`; `/workspace/sobp-sabo/epics/sobp-migration/PLAN.md`;
`/workspace/sobp-sabo/epics/sobp-migration/GATE2-SCORECARD.md`;
`/workspace/sobp-sabo/sobp-platform/ARCHIVED.md` (task 19 refresh);
`IDEAS/raw/2026-12-31-v1-epic-plan.md` step 6/10 checklist (`:115-118`,
`:163-164`).

## Per-task evidence (DB tasks 1–10)

| Task | Scope | Repo | State | Verify | Review | Pushed SHA | PR (DB) |
|---|---|---|---|---|---|---|---|
| M1 / task 1 | Migration inventory → `PLAN.md` | sobp-sabo | done | pass | approved | `be27652414b072cc303bca634bab2791246328c7` | https://github.com/spiros3p/super-agent-brain/pull/158 |
| M2 / task 2 | CONTEXT transfer → `BUSINESS.md`/`PLATFORM.md` | sobp-sabo | done | pass | approved | `e69826ab4cf29740378bf122e9ddd9d91c5efe78` | — (blank; `local_only=1` final review) |
| M3 / task 3 | HANDOFF/DEPLOYMENT transfer → `RUNBOOKS.md`/`OPERATIONS.md` | sobp-sabo | done | pass | approved | `fde6aea25c84b69b1bfd19c390a33396d21a7eb9` | — (blank; `local_only=1`) |
| M4 / task 4 | Assets move → `infra/` | sobp-sabo | done | pass | approved | `a4b3405687dab49d5cc4408c27e04af8d152a63b` | — (blank; `local_only=1`) |
| M5 / task 5 | Workflow move + brain `ci.yml` | sobp-sabo | done | pass | approved | `7fa271d4356566a8a694e03642dec7dd31313afe` | — (blank; `local_only=1`) |
| M6 / task 6 | `AGENTS.md` Sobp section | sobp-sabo | done | pass | approved | `ba82beac9050657e7be7e7e1b2ceed4ac7058f94` | — (blank; `local_only=1`) |
| M7 / task 7 | Runner JSON-logs backlog | sobp-runner-service | pushed_no_pr | pass | approved | `0a782be8c7f887f96c853b2f2c9d8193dc3c388b` | — (blank; `pushed_no_pr=1`) |
| M8 / task 8 | CMS webhook-contract docs | sobp-cms | pushed_no_pr | pass | approved | `6da27cd59ff9f619771074e5d7460ac03da8161d` | — (blank; `pushed_no_pr=1`) |
| M9 / task 9 | sobp-platform `ARCHIVED.md` verify | sobp-platform | pushed_no_pr | pass | approved | `65815487c12e262778a8e8966de7ad1f32bba7b5` | — (blank; `pushed_no_pr=1`) |
| M10 / task 10 | Gate 2 audit → scorecard | sobp-sabo | done | pass | approved | `d69599c5b045655e5f58992f2dcc7a2c13f7feeb` | — (blank; `local_only=1`) |

Final review in DB `runs` is bound to the pushed SHA (`bound_head` ==
`pushed_sha`, reviewer `opencode-go/glm-5.3-flash`) for every task 1–10.
Scorecard §2 (`GATE2-SCORECARD.md:80-103`): brain tasks 1–6 merged to main
(`315af18` lineage); remote branches `origin/opencode/7`, `opencode/8`,
`opencode/9` existed, changes not on those repos' main checkouts.

## Strict correct-PR count vs substantive count

Correct-PR checklist (v1 plan step 6, reused at step 10 Gate 2 ≥8/10):
verify passes at exact PR head SHA + remote SHA == local + PR opened +
diff in task scope + no manual git repair
(`IDEAS/raw/2026-12-31-v1-epic-plan.md:115-118,163-164`).

- **Strict: 0/10.** No task satisfies every clause:
  - *PR not opened — org access (tasks 7–9).* DB state `pushed_no_pr`,
    `pr_url` blank, final review `pushed_no_pr=1`. Remotes are org repos
    (`seo-organic-booster-platform/sobp-{runner-service,cms,platform}` per
    `git -C /workspace/sobp-sabo/<repo> remote -v`); verify+review passed at
    the pushed SHA, but no PR was opened at Gate 2 time.
  - *Manual git repair (M1/M2/M4).* Non-`sabo`-author commits interleaved in
    `git -C /workspace/sobp-sabo log`: M1 `7d060bf` (runner registration),
    `36ba2a6` (M1 draft, pending retry), `2a223f5` (pin gitleaks); M2
    `e69826a` "pin gitleaks path; M2 transfer draft (run 2)" — this is
    task 2's pushed SHA itself; M4 `0373564` (M4 draft, pending retry) and
    `c4aca2b` (scanner exception). Final `sabo(...)` commits follow them
    (author `sabo <sabo@localhost>` vs `super-agent-sipserver` above).
  - *Local-only brain tasks (tasks 2–6, 10).* Final review `local_only=1`,
    DB `pr_url` blank, landed by local merges in sobp-sabo (scorecard
    `GATE2-SCORECARD.md:82,14-15`) — no PR by construction. Task 1 is the
    exception with a recorded PR (#158) and no `local_only` flag, but the
    M1 manual repairs above still fail the no-manual-repair clause.
- **Substantive: 10/10.** Every task's work landed or was pushed, with
  `verify=pass` and GLM `review=approved` bound to the pushed SHA (table
  above). Tasks 7–9 being `pushed_no_pr` (not DB `done`) is a delivery-state
  fact, recorded as-is — not re-labelled.

So the v1 step-10 bar "≥8 correct PRs, no manual git repair" is **not met**
on the strict count, even though the migration work itself completed 10/10
substantively.

## Gaps remaining at audit time (M10 scorecard §3)

`GATE2-SCORECARD.md:105-163` (brain head `315af18` unless noted):

1. `infra/.env.example` missing; `env_file` default `../.env` absent; D3
   `PROXY_REQUIRED` unreconciled.
2. Registration missing at planned homes: zero service lines in
   `scripts/workspace.conf`; `PLATFORM.md` §Remotes/§Infrastructure/
   §Service-index and `OPERATIONS.md` branch map still placeholders
   (`sabo.toml` rows only a partial substitute).
3. Skills: no provenance for the 8 platform skills in
   `.agents/SKILL_SOURCES.md`; no per-service onboarding in any clone.
4. Docs floor missing in all 3 clones (no `AGENTS.md`/`CONTEXT.md`/
   `HANDOFF.md`/`docs/DEPLOYMENT.md`).
5. Knowledge stubs: ER/entity fields, topology diagram, Plan A decisions as
   a set, `pages_searched` detail, smoke-procedure runbook, full gotchas,
   `ATTENTION.md` verification-debt entries; backlog-15 not ticketed as a
   set (tasks 7–8 only partial).
6. D1 unresolved by evidence: named-volume wording cited from compose only,
   zero VPS `docker volume ls` evidence; stale `infra/postgres/.gitignore`.
7. No new-home deploy proof: no `docker compose` config run, no
   workflow_dispatch run, `SUBMODULE_PAT`/volume name unverified in-file.
8. `.env` owner audit/rotation: correctly not migrated, sign-off absent.
9. Branch disposition missing (sobp-platform branches, runner
   `opencode/sobp-ci-runner`, tasks 7–9 unmerged); task-9 `ARCHIVED.md`
   stale (only on unmerged `opencode/9`, claims predated brain merges).
10. Owner decisions Q1–Q6 not recorded as decided; stale wording in landed
    files (`AGENTS.md`, workflow header, submodule wording); no
    `sobp-cms/exports/` dir at root clone.

By-design non-migrations (not gaps): `.env` values, source `.gitignore`,
submodule mechanics, superseded/closed HANDOFF history, skills bulk into
brain, history rewrite (`GATE2-SCORECARD.md:160-163`).

## Closures landed after the audit (G-a..G-g)

DB tasks 11–19 are all `state=done`, `verify=pass`, `review=approved`.
Task titles give G-a/G-b/G-c/G-e/G-f explicitly; no sobp-sabo-labelled G-d
or G-g commit exists in `git log` — tasks 16–18 ("Docs floor") and task 19
(`ARCHIVED.md` refresh) are the post-audit landings that task 19's brief and
the refreshed `ARCHIVED.md` collectively report as "gap closures G-a..G-g
landed". Mapped here without inventing labels beyond that:

| Closure | DB task | Pushed SHA | Landed |
|---|---|---|---|
| G-a | 11 (sobp-sabo) | `e71c5d911b26d803226f91a19f37c6084e42899c` | Service registration: `scripts/workspace.conf` rows, `PLATFORM.md` §Remotes/§Service index/§Infrastructure |
| G-b | 12 (sobp-sabo) | `58d228d91082e82582cc5178a02db24ae50c8174` | `infra/.env.example` from source template reconciled to compose (squashed landing `bf71fd9` on main lineage per sobp-sabo log) |
| G-c | 13 (sobp-sabo) | `3637ef1e6fd53edace759a1287f0024969bacd99` | Provenance rows for the 8 sobp-platform skills in `.agents/SKILL_SOURCES.md`, not onboarded into brain |
| G-e | 14 (sobp-sabo) | `88d117055fe19c6195a538de1dc69e3e7a379dbf` | Plan A 14 decisions as a set in `BUSINESS.md`; smoke runbook + gotchas/`pages_searched` in `RUNBOOKS.md` |
| G-f | 15 (sobp-sabo) | `a68a3b60f690dfc9da3d46b5a54a9950b9e36d87` | Stale-wording surgical fix (plain-clone `infra/` layout), branch map, `ATTENTION.md` entries, `infra/README.md` env-location alignment |
| docs floor (16–18) | 16 cms `df14f2b2acdd91b088c84eb9f0baec3da92b9b99` PR #3; 17 runner `efc77347615d319ec35aa8ec79c4f51f6bebdf93` PR #4; 18 n8n `68263f4317cee69abf4f5e29ef5c7d57bddfc486` PR #3 | see left | Per-service `AGENTS.md` + `CONTEXT.md` docs floor (org PRs opened for these later tasks) |
| ARCHIVED refresh (19) | 19 (sobp-platform) | `f9dd0203e21ddd619d02948a2df0bb3d29c2aaeb`, PR #10 on `seo-organic-booster-platform/sobp-platform` | `ARCHIVED.md` rewritten to current truth; reports G-a..G-g landed, owner checks pending |

## Archive-readiness verdict

- **M10 scorecard: NOT archive-ready** (`GATE2-SCORECARD.md:3-10,165-185`).
  PLAN §5 criteria A1–A8 all unmet at audit (`:169-175`): gaps above, no D1
  VPS evidence (A2), no proven new-home deploy (A3), backlog/smoke not
  dispositioned (A4), `.env` audit unevidenced (A5), registration absent
  (A6), branches un-dispositioned (A7), docs floor missing (A8).
- **GLM whole-migration review concurs.** DB task-10 final review (run 70,
  `glm-5.3-flash`, approved): "the NOT-READY verdict follows from verified
  evidence"; verdict Ship on the scorecard itself. DB task-19 GLM review
  (run 139, approved) accepted the `ARCHIVED.md` refresh only with A1–A8
  explicitly unsigned and the owner gates intact.
- **After G-a..G-g (`ARCHIVED.md`, task 19): still not click-ready.** Owner
  items remaining before the GitHub archive click: (1) `.env`
  audit/rotation attestation, (2) D1 VPS volume evidence
  (`docker volume ls`), (3) one live deploy proof from sobp-sabo `infra/`,
  (4) the archive click itself (owner-only) — plus `SUBMODULE_PAT`
  creation in the sobp-sabo repo, listed in `ARCHIVED.md` as a pre-click
  item. PLAN A1–A8 sign-off is the owner's act; neither the scorecard nor
  `ARCHIVED.md` signs it.
