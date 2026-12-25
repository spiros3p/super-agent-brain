# Productization Plan for `super-agent-brain`

## 0. Executive Summary

`super-agent-brain` currently reads as a thoughtful, actively developed, single-maintainer engineering workspace for orchestrating agents across multiple repositories. Its strongest assets are:

- A coherent multi-repo orchestration model.
- Explicit guardrails and deterministic helper scripts.
- Candid documentation about what is missing.
- Real-world provenance from at least one multi-repo platform rollout.
- Active recent development.

Its weakest productization gaps are:

- No external validation or community adoption yet.
- No CI, release tags, changelog, or automated verification.
- Setup is interactive and attention-heavy.
- No `doctor` command to verify local readiness.
- No demo environment for a fast first successful run.
- A restrictive `MITNC-1.0` license that may create enterprise friction.
- Solo-maintainer support risk.

The goal of this plan is to turn the repository from a **promising, well-documented prototype** into a **trusted open-core product** with:

1. A clear buyer and value proposition.
2. A 5-minute first-run experience.
3. CI and release discipline.
4. A free self-hosted Community edition.
5. A paid Team Cloud and Enterprise layer.
6. A design-partner-led go-to-market motion.
7. Support automation that does not burn out a solo builder.

---

## 1. Product Positioning

### 1.1 One-Sentence Positioning

> **A coordination layer that lets one orchestrator agent work across all of your repositories, with persistent knowledge, swappable models, and deterministic guardrails.**

Alternative business-value framing:

> **Stop managing every repository as an isolated agent workspace. Give one orchestrator agent a shared brain, explicit guardrails, and a repeatable way to coordinate work across your whole platform.**

### 1.2 Ideal Customer Profile

Primary ICP:

- Small platform teams or full-stack teams.
- 3–15 repositories.
- Already using multiple coding agents such as Claude Code, Cursor, OpenCode, or similar.
- No unified orchestration layer across repositories.
- Technically comfortable with CLI tools, Git, and local agent workflows.

Secondary ICP:

- Individual senior developers who maintain multiple related repositories.
- AI-native engineering teams experimenting with multi-agent workflows.
- Platform engineers who want guardrails around agent actions.

### 1.3 Explicit Non-Goals

`super-agent-brain` should **not** become:

- A general-purpose agent framework competing directly with LangGraph or CrewAI.
- A coding agent itself competing with Cursor or Claude Code.
- A no-code “one-click app builder” for non-technical users.
- A hosted IDE or a replacement for existing coding assistants.

The product should sit **above** coding agents. It should coordinate them, constrain them, and preserve shared context across repositories.

### 1.4 Core Differentiation

The market already has:

- Coding agents that generate code.
- Static analysis and security scanners that inspect code.
- Issue trackers that track work.

The gap is the **coordination layer**:

- Which agent should work on which repository?
- What shared context should persist across repositories?
- What guardrails must every agent respect?
- How do you route work across models and harnesses?
- How do you verify that an orchestrated action is safe and repeatable?

That coordination layer is the product.

---

## 2. Minimum Viable Product

The current five-phase interactive setup is the biggest adoption barrier. The MVP should focus on reducing time-to-first-success, not adding new orchestration features.

### 2.1 Required MVP Commands

#### `super-agent init`

Purpose:

- Detect local Git repositories.
- Identify basic tech stacks.
- Generate a default `workspace.conf`.
- Write default routing and guardrail configuration.
- Require zero interaction by default, or at most three questions.

Success criterion:

> A new user can go from `git clone` to a configured workspace in under 5 minutes.

#### `super-agent doctor`

Purpose:

- Verify required harness binaries such as `dsh`, `opencode`, `claude`, or `cursor`.
- Check model endpoint connectivity.
- Verify required scripts are executable.
- Validate workspace configuration completeness.
- Check guardrail files and routing configuration.
- Output a readable pass/fail checklist.

Success criterion:

> A user can diagnose most setup failures without opening an issue.

#### `super-agent demo`

Purpose:

- Spin up a minimal two-repository demo.
- Run one orchestrated task across both repositories.
- Show guardrail checks, routing decisions, and execution logs.

Success criterion:

> A first-time user sees a real orchestrated run in under 60 seconds.

### 2.2 MVP Completion Standard

The MVP is complete when a stranger can:

1. Clone the repository.
2. Run one install command.
3. Run `super-agent init`.
4. Run `super-agent doctor`.
5. Run `super-agent demo`.
6. See a successful orchestrated multi-repo execution log.

Without reading a long README first.

---

## 3. Licensing and Commercial Model

### 3.1 Current License Problem

The repository currently uses `MITNC-1.0`, which is MIT with a restriction excluding Anthropic, PBC and affiliates. This creates legal review overhead for companies that use Anthropic products and makes the project non-standard for many open-source adopters.

### 3.2 Recommended License Strategy

Move the Community edition to **Apache 2.0** or a clean MIT license without the Anthropic exclusion.

Keep commercial restrictions only in:

- The hosted Team Cloud service.
- Enterprise-only features.
- Private deployment and compliance capabilities.

The principle:

> Use the open-source core to build trust and adoption. Use the hosted and enterprise layer to build revenue.

### 3.3 Open-Core Packaging

| Tier | What Is Included | Suggested Pricing |
|---|---|---|
| **Community** | Full orchestrator engine, single-workspace multi-repo orchestration, all guardrail scripts, local SQLite state, CLI, self-hosted | Free |
| **Team Cloud** | Hosted orchestrator, always-on execution, webhook-driven runs, multi-workspace organization support, persistent state dashboard, Slack/Teams notifications, team roles, 99.9% SLA | **$49 per active agent per month** |
| **Enterprise** | SSO/SAML, audit logs, private deployment, compliance guardrails, custom guardrail policies, dedicated support, onboarding | **$199 per active agent per month** or annual seat-based pricing |

### 3.4 Definition of “Active Agent”

An active agent is:

> An agent that executed at least one pipeline stage during the billing period.

Do not charge for idle seats. Charge for agents that actually perform orchestrated work.

### 3.5 Why This Pricing Works

A team with three active agents pays about $147/month. That is comparable to a few coding-agent seats, but the value is **additive**:

- It does not replace Cursor or Claude Code.
- It coordinates them.
- It adds shared context, guardrails, routing, and multi-repo orchestration.

This is easier to sell than a replacement product.

---

## 4. Engineering Roadmap

### P0 — Adoption Blockers

These must be fixed before serious productization.

#### 4.1 CI and Automated Tests

Add GitHub Actions that run:

- `scripts/run-tests.sh`
- Shell linting such as `shellcheck`.
- Python static checks if applicable.
- Configuration validation tests.
- Guardrail script unit tests.

Requirement:

> Every merge must be green.

#### 4.2 `doctor` Command

Implement a diagnostic command that checks:

- Harness binaries.
- Model endpoints.
- Script permissions.
- Workspace configuration.
- Routing files.
- Guardrail completeness.

Output should be human-readable and machine-parseable.

#### 4.3 Non-Interactive Setup

Add:

```bash
super-agent init --non-interactive
