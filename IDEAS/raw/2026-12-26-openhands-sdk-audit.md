# OpenHands Software Agent SDK audit — portable mechanics for super-agent-brain

Source: https://github.com/OpenHands/software-agent-sdk @ `a0ff958` (depth-1 clone, 2026-12-26).
Method: structure/module inventory + key files read. No code run.

## Identity

This repo is the agent engine behind OpenHands Cloud/Canvas/CLI: Python SDK
(`openhands-sdk`: agent loop, conversation/event store, context, security,
skills, profiles, hooks, critic, trajectory), tools (`openhands-tools`:
terminal, file_editor, apply_patch, browser_use, delegate, task_tracker...),
workspaces (`openhands-workspace`), Agent Server (REST/ACP host, Docker/K8s
runtimes), TS clients. 2,450 files. Brain is shell+markdown: nothing ports as
code. Portable value = runtime mechanisms that have shell/markdown analogs.

## Mechanisms present

- **Skills with typed triggers** (`sdk/skills/`, `sdk/context/`): `Skill`
  with `trigger=None` (always-active repo context), `KeywordTrigger`
  (keywords in user message), `TaskTrigger` (task-type conditions),
  `PathTrigger` (path-scoped "rules"). `AgentContext` composes skills +
  runtime context (datetime default). This is the classic microagents
  concept, now in SDK core.
- **Context condenser** (`sdk/context/condenser/`): pluggable condensers —
  LLM-summarizing, no-op, pipeline composition — producing condensation
  summary events when context overflows.
- **Stuck detector** (`sdk/conversation/stuck_detector.py`): scans last 20
  events for repeating action-observation cycles, action-error cycles,
  agent monologue, alternating patterns, context-window errors; thresholds
  configurable (`StuckDetectionThresholds`).
- **Security analyzer ensemble** (`sdk/security/`): per-action risk levels
  LOW/MEDIUM/HIGH/UNKNOWN (`risk.py`, ordered, UNKNOWN excluded from
  comparisons), analyzer base/interface + ensemble composition, LLM analyzer,
  shell AST parser (`_shell_ast.py`, `shell_parser.py`), confirmation policy
  (`confirmation_policy.py`: HIGH requires confirmation), defense-in-depth dirs.
- **Critic** (`sdk/critic/impl/`): post-run critics — agent-finished critic,
  empty-patch critic, pass critic; structured `CriticResult`.
- **Conversation hooks** (`sdk/hooks/`): lifecycle hook config/executor/
  manager, hook execution events.
- **Profiles** (`sdk/profiles/`): agent profiles with store, resolver,
  seed profiles, profile refs — named reusable agent configurations.
- **Event store + trajectory** (`sdk/event/`, `sdk/trajectory/`): append-only
  typed events (action, observation, error, condensation, confirmation,
  hook execution, LLM completion log), conversation persistence/stats,
  trajectory export.
- **Secret registry** (`sdk/conversation/secret_registry.py`,
  `sdk/secret/`): registered secrets kept out of model-visible events.
- **Subagents** (`sdk/subagent/`): registry/load/schema with scope
  (`scope.py`) — scoped subagent definitions.
- **Tools**: terminal, file_editor, apply_patch, glob/grep, browser_use,
  task_tracker, delegate, child_conversation, ask_user/oracle, workflow.
- **Testing LLM** (`sdk/testing/test_llm.py`): deterministic fake LLM for
  offline agent tests.
- **Workspaces**: local machine or ephemeral Docker/K8s via Agent Server;
  ACP server support for third-party agents.

## Port candidates for super-agent-brain

### P0 — cheap, direct analogs exist

1. **Skill trigger taxonomy**: formalize always / keyword / task / path
   triggers in brain skill conventions (frontmatter or SKILL_SOURCES
   register). Brain today matches skills by description text only. Path
   triggers sharpen child-repo context loading (rules apply only under
   matching paths — same shape as role-scope globs). Highest precision gain
   per line spent.
2. **Post-run critics**: empty-patch critic (executor finished, diff empty),
   finished-without-evidence critic (claims done, no test/PR evidence).
   Shell-implementable in `queue-pump.sh`/`orchestrator-jobs.sh` post-run
   step: fail loud + block instead of trusting exit 0. Cheap, catches a
   whole failure class the wrapper currently cannot see.
3. **Stuck-loop detection over dispatch evidence**: repeat patterns over
   recent dispatch-log/last-run rows (same lane + same error ≥N, monologue
   = repeated dispatches without owner input). Park + notify via COMMS
   instead of retrying. Thresholds/window portable as awk; 20-event window
   and repeat minimums 3–4 (action-error/monologue 3, action-observation 4;
   SDK defaults) are sane starting constants.

### P1 — structural

4. **Action risk levels + confirmation policy**: brain governor classifies
   orchestrator actions R0–R3; SDK adds per-action LOW/MED/HIGH with
   ordered comparisons and HIGH→confirmation-required mapping, plus shell
   AST parsing of commands. Portable: risk tag on briefs/dispatches,
   dangerous-shell lint alongside `check-brief-secrets.sh`, ensemble =
   several cheap detectors before LLM judgment.
5. **Context condenser pipeline**: formal compaction step when dispatch
   context grows: staged condensers (truncate → summarize → digest pointer)
   writing summary state the next dispatch reads. Extends structured-digest
   work (IDEA-010) from daily artifact to in-flight context control.
   Note INDEX itself is already a condenser for raw files — same pattern,
   second surface.
6. **Lifecycle hooks convention**: named pre-dispatch/post-run hooks with
   config + executor + execution events. Brain has opt-in preflight pattern;
   formalizing hook names/points (without new machinery v1) makes extension
   points explicit instead of accreted flags.
7. **Secret registry pattern**: per-ticket registered secrets redacted from
   every log/evidence surface (dispatch log, verdicts, digests). Brain has
   brief scanning; registry makes redaction systematic, not per-surface.

### P2 — later

8. **Trajectory export**: per-ticket evidence bundle export (events +
   artifacts) for postmortems. Brain dispatch-log + git history cover most;
   export format is the gap.
9. **Deterministic test-LLM fixture**: one mock-executor fixture reused by
   suites instead of per-suite curl/dsh stubs. Unification, not new power.

## Reject

- **SDK as executor seat**: adopting Python agent framework replaces dsh/
  opencode seats — governance/product decision, not a port. Brain stays
  shell+markdown by charter.
- **Ephemeral Docker/K8s workspaces + Agent Server**: conflicts ADR-009
  zero-worktree/single-local posture; remote runner already covers
  off-box execution in brain shape.
- **Tool implementations** (terminal/file_editor/browser_use...): brain
  executors are external CLIs; nothing to port into shell.
- **ACP/MCP server code**: interop watch item only (cf. OpenHands audit P2).

## Brain conflicts to respect

- ADR-009 zero worktrees; max 1 local executor; review stays local.
- SSOT + thin AGENTS.md: new conventions land in owning homes
  (ROUTING/REVIEW/skills), pointers elsewhere.
- Skills are local/platform-owned; trigger taxonomy is convention text,
  no runtime loader needed v1.
