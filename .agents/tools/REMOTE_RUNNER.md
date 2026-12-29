# Remote opencode runner

Runner at `http://127.0.0.1:4096` (override with `OPENCODE_RUNNER_URL`).
Non-loopback runner URLs must use `https` (loopback `127.0.0.1`/`localhost`/`[::1]` may use `http`; `0.0.0.0` counts as non-loopback); malformed URLs and non-http(s) schemes are refused before any session/API call.
Trusted non-loopback `http` opt-in: `OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1` (exact `1`; script prints a WARN naming the URL — credentials may be exposed in cleartext).
Auth: Basic `opencode` + password from `OPENCODE_RUNNER_PASSWORD` or
`~/.config/<workspace-slug>/opencode-runner.env` (0600). Never print the password.
Password travels only in a curl stdin config (`curl -K -`); never in argv, so
it never shows in `ps`. Runner holds its own `GITHUB_TOKEN`; never send ours
(`GH_TOKEN`/`GITHUB_TOKEN` never leave this machine). Residual risk: Basic
auth travels over the configured HTTP runner URL; run the runner on a trusted
network or behind a TLS/reverse-proxy tunnel.

## Commands

```sh
scripts/remote-opencode-exec.sh health
scripts/remote-opencode-exec.sh fetch <owner/repo> [ref] --model opencode-go/muse-ember-1.1 [--variant high]
scripts/remote-opencode-exec.sh run <owner/repo> [ref] --ticket <short> --model opencode-go/muse-ember-1.1 [--variant high] [--task-class <class>] [--no-push] [--owner-confirmation <reference>] --prompt "<task>"
scripts/remote-opencode-exec.sh run <owner/repo> [ref] --ticket <short> --model opencode-go/muse-ember-1.1 -- "<task>"
scripts/remote-opencode-exec.sh review-handoff <session-id> /workspace/<dir>
```

File layout (audit-p0 B6): `remote-opencode-exec.sh` is a thin entry
(usage + dispatch). It sources, into the same shell process,
`remote-api.sh` (URL gate, auth/curl transport, session create/poll/
interrupt, permission/form gates, marker parsing, lock/slot helpers),
`remote-payload.sh` (prompt gates, body builders, reply parsing,
lane/model/variant resolution, dispatch-log state), `remote-push.sh`
(finish-session push flow + `cmd_run`), and `remote-maintenance.sh`
(fetch-repo, main-dir prep, review-handoff, health/fetch). CLI surface,
exit codes, and lock-FD discipline are unchanged.

Env: `OPENCODE_RUNNER_MODEL` sets the required model (`--model`
flag wins; no lane-file default). `OPENCODE_RUNNER_VARIANT` sets the default variant (`--variant`
flag wins, then lane file `.variant`; empty omitted). Model is required for
both fetch and run (lane file supplies agent/variant only, never model); missing model exits 64. `OPENCODE_RUNNER_WAIT_TIMEOUT`
(default 600) is the single deadline for fast-path wait POST plus fallback
poll. `OPENCODE_RUNNER_MAX_SESSION_SEC` (default 3600) is a hard max
session age: the effective deadline is `min(WAIT_TIMEOUT, MAX_SESSION_SEC)`
even when the caller timeout is larger (invalid/non-positive cap falls
back to 3600 loudly). `OPENCODE_RUNNER_POLL_INTERVAL` (default 3) sets fallback poll seconds.
`OPENCODE_RUNNER_LOCK_DIR` (default `$TMPDIR` or `/tmp`) holds per-repo
`flock -n` locks (and the remote slot lockfiles below). `OPENCODE_RUNNER_MAX_CONCURRENT`
(default unset = uncapped) caps concurrent `fetch`/`run` wrappers; see §Remote concurrency cap.
`OPENCODE_EXEC_STATE` (default
`<platform-root>/.opencode-exec`) holds dispatch log + last-run files.

- `health`: GET `/api/session` probe. Fail closed. Exit 2 if password
  missing, exit 1 if unreachable/unauthorized.
- `fetch`: needs `--model` (or `OPENCODE_RUNNER_MODEL`). Session at
  `/workspace`, sets model+variant, sets agent `build`, prompts `Run fetch-repo
  <owner/repo> [ref]`, waits, returns `/workspace/...` path on stdout. Holds
  the per-repo `flock -n` lock (fails fast when busy). Logs one TSV line plus
  per-ticket last-run. No local clone. `--owner-confirmation` refused on
  `fetch` (exit 64: no ticket/brief to bind; flag is `run`-only).
- `run`: `build`/`build-fallback` plus the read-only `audits`/`architect`
  lanes (allowed: `build`, `build-fallback`, `audits`, `audits-fallback`,
  `architect`, `architect-fallback`; rejected with exit 64: `review`,
  `review-fallback`, `planning`, `planning-fallback`, `decisions`,
  `decisions-fallback`). Audits/architect run sessions use the `plan`
  agent (read-only, edit/bash denied). Read-only is true only for the run
  session: the fetch session and the mandatory main-dir prep session run
  with the `build` agent (shell allowed) to fetch and safe-attach
  `opencode/<ticket>`. `--ticket` is required: every run first fetches the repo, then runs
  a mandatory main-dir prep session at the clone dir (fetch origin, clean
  check, safe-attach to `opencode/<ticket>` from [ref or BASE derived from origin/HEAD]; returns to BASE before attaching when the tree is clean, so a stale ticket branch cannot wedge the next run; blocked marker
  on dirty | wrong-branch (BASE checkout fails) | branch-has-commits), then sessions in the main
  checkout, sets model+variant, sets the lane agent, prompts the lane-header
  task, waits, prints the final assistant message + session diff. The run
  diff is best-effort-with-warning: a `fetch_diff` failure prints a loud
  `WARN: diff unavailable` naming session + dir on stderr and the run
  continues — except `--no-push` runs, where the diff is the deliverable
  and a diff failure exits nonzero. (Contrast `review-handoff` below,
  which is fail-closed on diff failure.) Holds the
  per-repo lock. Logs one TSV line plus last-run. The build task session
  leaves changes uncommitted; then `build`/`build-fallback` runs a second
  finish session in the same clone (agent `build`) whose prompt NEVER asks
  the model to stage/commit/push: leave changes uncommitted, end with the
  done marker (sha optional, ignored if present). The finish prompt
  refuses a wrong branch (not `opencode/<ticket>`, or `dev`/`main`/`production`)
  and empty changes (marker `status=blocked reason=no-changes`, skipped cleanly). On a done
  marker the wrapper enforces marker branch == `opencode/<ticket>`, takes
  status/branch only from the strict marker final line, then runs the
  scripted-commit helper itself in the local clone
  (`OPENCODE_REMOTE_LOCAL_CLONE_DIR`, default the clone dir path when the
  runner shares this filesystem): stage, credential-scan, commit
  `"<lane>(<ticket>): sabo dispatch"`, push (never force). Helper outcomes:
  `0` pushed sha verified == remote ref; `10` no-changes; `21`
  credential-blocked (nonzero, loud, finish reply preserved);
  `22` wrong-branch blocked; `23` push-failed error naming the local sha.
  A model-claimed marker sha is IGNORED (stale sha never trusted).
  Otherwise it prints `BLOCKED push`/`ERROR` and exits nonzero. After a verified push
  the local wrapper calls `scripts/pr-create.sh --repo <repo> --base dev
  --head opencode/<ticket>` (never `production`; never merge; never tag) with
  the `## Agents & models` footer; an existing PR for the head is reused and
  its URL reported. Stdout and the dispatch log carry the branch SHA + PR URL.
  Outcomes rows: `dispatch-outcomes.tsv` rows are written at this push
  flow's terminal points only (rc=0 head=pushed sha after a non-empty PR
  URL; post-push failures rc=1) — read-only lanes, `--no-push`, and
  no-changes skip. Audits/architect never push (read-only `plan` agent). `--no-push` suppresses
  finish+push+PR for any lane (diagnostic runs). Remote build output still uses the branch/PR
  handoff (remote never merges).
- `run` owner confirmation: `--owner-confirmation <reference>` is accepted
  on `run` only. Contract pointer (single home): configured
  `OWNER_CONFIRM_USER` login must author the reference, containing the
  exact `SABO-APPROVE ticket=<t> brief-sha256=<hex>` phrase (canonical
  hash = brief minus trailing newlines) — see `scripts/owner-confirm.sh`
  header.
- `review-handoff`: prints final assistant text + raw diff for a session id,
  then local `git apply` + local review commands. Never applies or merges.
  Fail-closed on diff failure (nonzero, no local-apply hints) — unlike the
  `run` diff above, which is best-effort-with-warning except for `--no-push`.
- Merge path: `scripts/pr-merge.sh <owner/repo> <pr>` (stamps Reviewer from
  `opencode/models/review.json`, refuses `production` base and any base outside
  `PR_MERGE_ALLOWED_BASES` (default `dev`), never tags).
  PRs come from `scripts/pr-create.sh` (fail-closed `## Agents & models`
  footer: `OPENCODE_AGENT` + `OPENCODE_MODEL` required); audit with
  `scripts/check-pr-provenance.sh --last 10 <owner/repo>`.

## Remote concurrency cap

- Knob: `OPENCODE_RUNNER_MAX_CONCURRENT`. Unset/empty = uncapped (today's
  behavior: per-repo lock only). Integer >= 1 activates the cap.
  `0`, negative, or non-integer values exit 64 fail-closed pre-session.
- Mechanism: numbered slot lockfiles `remote-slot-<i>.lock` (i = 1..N)
  in `OPENCODE_RUNNER_LOCK_DIR` — the same lock dir that holds the
  per-repo locks, so one directory carries both lock families.
  `fetch`/`run` acquire the per-repo `flock -n` lock first, then try
  the slots in order (`flock -n`, fd held for process life); first win
  holds. A slot is never held while failing repo-busy.
- Over-cap: refuse exit 1 with `remote concurrency cap reached (N
  active); retry` — distinct from the repo-busy message. There is NO
  waiting/queueing in this runner: retry is the caller's job.

## API contract (exact)

- `POST /api/session` body `{location:{directory}}` (no title, no model).
  Session id parsed from `data.id` (fallback `.id` only).
- After EVERY create: `POST /api/session/{id}/model`
  `{model:{providerID:"<before first />",id:"<after first />",variant?}}`
  (variant omitted when empty; precedence `--variant` flag, then
  `OPENCODE_RUNNER_VARIANT`, then lane file `.variant`), then
  `POST /api/session/{id}/agent` `{agent:"build"|"plan"}` (agent from lane
  file; fetch uses `build`), then `POST /api/session/{id}/prompt`
  `{text}` (flat, no wrapper) where text is the lane header (lane, agent,
  model, variant, ticket, task-class plus build-may-edit (never
  stage/commit/push yourself; wrapper scripted-pushes post-session) or
  plan-readonly rules) plus the task. Audits/architect run sessions are
  forced to `plan` even when the lane file declares `build`; fetch and
  main-dir prep sessions always use `build` (shell allowed).
- `POST /api/experimental/session/{id}/wait` body `{}` (fast path first, timeout is the
  remaining single-deadline budget). On HTTP 503/404, curl timeout/failure,
  or empty/timeout, fall back to polling
  `GET /api/session/{id}/message?order=desc&limit=10` every
  `OPENCODE_RUNNER_POLL_INTERVAL` secs (default 3) until a COMPLETE
  assistant reply (finish stop/completed or status completed with non-empty
  text; finish tool-calls and streaming partials ignored); on single-deadline
  timeout die with the session id. Never loops forever. Shared by fetch and run via `wait_session`.
  The deadline is capped by `OPENCODE_RUNNER_MAX_SESSION_SEC` (default
  3600). On timeout or pending-permission abort, `wait_session` calls
  `POST /api/session/{id}/interrupt` (`api_interrupt_session`, same Basic
  auth via curl `-K -` stdin), then verifies with `GET /api/session/{id}`:
  a failed interrupt call or a still-running session is loud on stderr
  (`interrupt sent but session still running`), and the return stays the
  original nonzero timeout/abort code — never converted to success.
- Model required for both fetch and run (no lane-file default; lane file
  supplies agent/variant only): `--model providerID/id` (or
  `OPENCODE_RUNNER_MODEL`; flag wins). Missing model exits 64. After each
  session create (fetch session and run session),
  `POST /api/session/{id}/model`
  `{model:{providerID:"<before first />",id:"<after first />",variant?}}`.
  Variant precedence: `--variant`, `OPENCODE_RUNNER_VARIANT`, lane file
  `.variant`; empty omitted (key absent). Session create never carries a
  model field. Value without a slash is rejected (exit 64). Allowlist mirrors
  `opencode-exec.sh` (`opencode-go/*`, `nvidia/*`,
  `opencode/deepseek-v4.1-flash-free` only; paid `opencode/*` rejected,
  exit 64; `nvidia/*` GLM models pass the model allowlist, but designer/tester
  lanes stay local by lane allowlist). No runner default: every session gets an explicit
  model. Examples: build `run acme/app --model
  opencode-go/muse-ember-1.1 -- "do the thing"`; review/planning/decisions
  stay local
  with `opencode-exec.sh --lane review --ticket <short> --dir <main-dir> --task-class review -- "review the change"`. `GET /api/model`
  lists available models for manual lookup.
- Poll loop also checks `GET /api/session/{id}/permission` and
  `/api/session/{id}/form` (`data` arrays) each round. Any pending id
  aborts nonzero and prints session id + request ids. Remote never
  auto-approves. Manual recovery is direct API calls (e.g. curl; the
  wrapper has no reply subcommand): `POST
  .../permission/{id}/reply` `{decision:once|always|reject}`, `POST
  .../form/{id}/reply` `{answer:{...}}`,
  `DELETE .../form/{id}?message=...`.
- Scripted commit (`scripts/scripted-commit.sh`, sourced by both wrappers):
  `scripted_commit_push <dir> <expected-branch> <ticket> <message>` stages
  (`git add -A`), then runs BOTH credential scans. (1) Staged pre-commit
  scan, BEFORE commit — scanner 1 sibling `check-brief-secrets.sh` fed the
  staged diff on stdin, scanner 2 `gitleaks` ONLY if on PATH
  (version-defensive: `detect --source <staged-diff>` with
  `--no-git`/`--redact` only when the installed version's help advertises
  them; absent gitleaks logged + skipped). (2) Post-commit range scan,
  before push (`gitleaks` only, if on PATH): `gitleaks git
  --log-opts=<base>..HEAD` (version-defensive `--redact`, or `detect
  --no-git` on the range diff when `git --log-opts` is not advertised),
  where `<base>` resolves in order: recorded
  `branch.<expected-branch>.opencodeBase` (to its remote ref/sha) →
  `@{upstream}` → `origin/<expected-branch>` → `origin/HEAD` default base
  (`symbolic-ref refs/remotes/origin/HEAD`) → git empty tree (last resort
  only). Then it pushes `origin <branch>` (never force). Codes: `0` pushed
  (sha only on stdout), `10` no-changes, `21` credential-blocked — two
  shapes: staged-block (no commit created, tree left dirty unstaged) and
  range-block (local commit kept unpushed, tree clean) — `22` wrong-branch,
  `23` push-failed (local commit kept, sha printed), `24` other.
  Scanner(s)/range ran are logged to stderr.
- `GET /api/session/{id}/message?order=desc&limit=10` (newest first; the
  first assistant message wins)
- `GET /api/vcs/diff?location[directory]=<dir>&mode=working` (directory
  URL-encoded via `curl --get --data-urlencode 'location[directory]=...' ...
  --data mode=working`). Response `data[]` holds `{file,patch,...}`; the
  printed diff is the concatenated `data[].patch` unified diffs for local
  `git apply`. V1 shapes (old diff endpoints, git mode, `/question`) are
  gone. `review-handoff` prints the message plus the diff plus local
  commands.
- Locks: one `flock -n` lock per repo (`owner_repo` slug) in
  `OPENCODE_RUNNER_LOCK_DIR`; second holder fails fast (exit 1).
  Optional global cap: `OPENCODE_RUNNER_MAX_CONCURRENT` slot lockfiles
  in the same dir (see §Remote concurrency cap).
- Logging: one TSV line per fetch/run in
  `<state>/dispatch-log.tsv` (11 columns remote-written: `ts_epoch ts_iso
  lane agent model variant ticket task_class reason repo dir`, variant `-`
  when empty, dir empty for remote rows; the local writer appends a 12th
  `risk` column) plus per-ticket `last-run.txt` with the session id.

Prompt/diff bodies follow runner contract; adjust only if runner returns 4xx.

## Machine final line, interrupt, max age (audit-p0 G6; sha optional G7)

- Gated sessions (fetch, main-dir prep, finish) carry a wrapper-appended
  instruction: the reply's last non-empty line (trailing blank/CR-only
  lines ignored) must be exactly one of
  `SABO_RESULT status=done branch=<branch> [sha=<40hex>]` or
  `SABO_RESULT status=blocked reason=<single-token-no-spaces>` (exact key
  order, single spaces, nothing after the final line). The sha field is
  OPTIONAL (present only in 40hex shape when given) and is IGNORED at the
  finish/push site — the wrapper verifies the scripted pushed sha against
  the remote ref itself, never a model-claimed sha. `parse_final_result`
  accepts only that last non-empty line; a marker on any earlier line
  (prose after it, or inside a fenced block) does not match. Malformed
  markers (short sha, extra tokens, wrong order) do not match. Status comes only from
  the marker — prose mentioning blocked elsewhere is ignored; the old
  substring classification is gone. No marker is a hard error:
  `require_final_result` saves the full reply to
  `<state>/<ticket-or-session>-transcript.txt`, names the path on stderr
  with `no machine final line`, and the exit stays nonzero.
- Post-hoc verification: prep still verifies the reported main
  checkout path (from the reply body) and marker branch; finish verifies
  marker branch == `opencode/<ticket>`, then the scripted push runs and
  its pushed sha (helper stdout) must == remote
  ref before opening/reusing the dev PR. No-changes is encoded as
  `status=blocked reason=no-changes` (finish marker) or helper exit `10`.
  The old `classify_push_reply` model-commit semantics are removed: status
  comes from the marker parse, push outcome from the helper result.
  Fetch validates the marker format
  and still extracts the `/workspace/...` path from the body.
- Not marker-gated (deliberate): the main build task session and
  `review-handoff` only hand off text/diff — no downstream success
  classification depends on them, plan lanes cannot produce a git SHA
  (read-only, no shell), and the finish session is the delivery gate.
- Timeout/abort interrupt: `POST /api/session/{id}/interrupt`, then
  `GET /api/session/{id}` state verification (see wait bullet above).
- Hard max session age: `OPENCODE_RUNNER_MAX_SESSION_SEC` (default 3600)
  caps the effective wait deadline at `min(caller, cap)`. Concurrency:
  per-repo `flock -n` lock, serial fetch → prep → build → push per
  wrapper; the optional global cap is `OPENCODE_RUNNER_MAX_CONCURRENT`
  (unset = uncapped beyond the per-repo lock; refuse-not-queue — see
  §Remote concurrency cap).

## Offline tests

```sh
bash scripts/test-remote-api.test.sh
bash scripts/test-remote-push.test.sh
bash scripts/test-remote-maintenance.test.sh
```

No network. Fixtures in `scripts/remote-opencode-exec.fixtures/` cover
newest-first order plus content-string, content-array, parts-array,
info/parts, live `.type` + content-array and v2 `type` + `finish` message
shapes, plus `data.id` session create, flat
`{text}` body, `{location:{directory}}` body, `/api/vcs/diff`
URL-encoding plus `data[].patch` concat, experimental wait fast-path plus
COMPLETE-only poll fallback
(partial-then-done, partial timeout, explicit timeout arg, single-deadline
remaining, worst-case bound, tool-calls-then-stop), `{model:{providerID,id}}`
slash-split plus variant omit/include plus precedence plus invalid rejection
plus required-model gates plus allowlist, agent body/POST plus lane
derivation plus exact build/plan headers, mandatory main-dir prep (branch
naming, ref default, fixed prompt, path + branch parse + verify, BLOCKED
dirty/wrong-branch aborts, prep-before-build order, build-task no-commit suffix) plus scripted delivery (finish prompt exact + no model git add/commit/push grep proof, build-only finish, --no-push suppress, production base refused, marker parse with optional sha, SHA+PR URL in stdout and log, head-unchanged skips PR, BLOCKED push nonzero, real-helper local-clone integration: no-sha marker pushed+verified vs tip, stale marker sha ignored, planted credential blocked) plus
per-repo slug/lock plus second-holder fail-fast, dispatch-log exact lines plus
last-run exact content, and review-handoff final/diff/apply/review hints,
plus G6 interrupt-on-timeout/abort (stub-log POST interrupt before GET
verify, interrupt-failure stays nonzero, still-running is loud), max-age
cap, and SABO_RESULT final-line parsing (marker wins over prose, blocked
marker, malformed/short-sha/extra-token/wrong-order rejected, prose-only
transcript hard error at fetch/push sites).
Tests force `OPENCODE_RUNNER_ENV=/nonexistent`
and unset the password so they can never hit the real runner.

## Dispatch rule

Remote runner is priority for task work when `health` passes (2 attempts x
5s). Remote build sessions are capped by the hard max session age
(`OPENCODE_RUNNER_MAX_SESSION_SEC`, default 3600) and interrupted on
timeout/abort; global remote concurrency is capped only when
`OPENCODE_RUNNER_MAX_CONCURRENT` is set (per-repo lock, serial flow —
no queue; over-cap refuses). Remote runs build/build-fallback plus the read-only audits/architect lanes (plan agent). Local
opencode runs up to `LOCAL_MAX_EXECUTORS` globally (default 1),
max 1 per repo. Fallback to local only on
unreachable/auth failure. Never run both as priority for one ticket. Local
path: `scripts/executor-mode.sh ensure-local`, then local opencode CLI
(`scripts/opencode-exec.sh`); after terminal state/merge run
`scripts/executor-mode.sh stop-local`. Local executor is ephemeral
`opencode run`; `opencode-web` stays STOPPED (never start it); `code-server`
is not touched by this script (status read only). Review protocol unchanged (external `review`
lane, different family, findings to `build`).
