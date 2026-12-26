# Market Analogues for `super-agent-brain`

## Purpose

This document identifies products in the market that can serve as business-model templates for productizing `super-agent-brain`.

The key finding is that no single product is an exact match, but together the closest analogues define a clear monetization pattern:

> Open-source core → per-user or per-agent hosted tier → enterprise governance tier.

The closest direct analogues are:

- **Tembo**
- **ai-sdlc**
- **Paradev**

The strongest open-core reference is:

- **OpenHands**

The strongest governance and multi-repo coordination references are:

- **Acidni AI SDO**
- **Zencoder**

---

## 1. Direct Analogues: Multi-Repo and Multi-Agent Orchestration

### 1.1 Tembo

Tembo is the closest “agentic development environment” analogue.

It is a cloud platform where engineering teams run, orchestrate, and review AI coding agents across repositories, tickets, alerts, and communication tools.

Key characteristics:

- Agent-agnostic.
- Supports Claude Code, Codex, Cursor, and OpenCode.
- Supports models from Anthropic, OpenAI, Google, and Grok.
- Runs each agent session in an isolated cloud VM preloaded with the repository and dependencies.
- Pricing is per user plus a usage allowance.

Pricing:

| Plan | Price | Included |
|---|---:|---|
| Pro | $60/month | Up to 5 users, $90 monthly usage |
| Max | $200/month | Up to 10 users, $400 monthly usage |
| Enterprise | Custom | Self-hosted VPC |

Why it matters:

Tembo validates that teams will pay for a layer that coordinates existing coding agents, not for another coding agent.

Its per-user plus usage model is a direct precedent for a Team Cloud tier.

---

### 1.2 ai-sdlc

ai-sdlc is the most explicit open-core plus active-agent pricing blueprint.

Its commercial model is:

| Tier | Price | License / Notes |
|---|---:|---|
| Community Edition | Free | Apache 2.0 |
| Team Cloud | $49 per active agent per month | Hosted |
| Enterprise | $199 per active agent per month | Annual commitment |

The rationale:

> An “active agent” is an agent that executed at least one pipeline stage in the billing period.

At $49 per active agent per month, a team with three active agents pays about $147 per month. That is comparable to three Cursor Pro seats, but it delivers orchestration value on top of the coding agents the team already pays for.

ai-sdlc also argues that nobody monetizes the AI SDLC orchestration layer yet:

- Cursor, Copilot, and Codex monetize code generation.
- SonarQube and Snyk monetize scanning.
- Jira and Linear monetize tracking.
- The coordination layer is the gap.

Why it matters:

This is almost exactly the pricing architecture recommended for `super-agent-brain`.

It should be treated as a validated template, not a guess.

---

### 1.3 Paradev

Paradev is a local-first agent workspace that runs multiple CLI coding agents in parallel, with worktree isolation, review, and pull-request integration.

Pricing:

| Plan | Price |
|---|---:|
| Free | $0 |
| Pro | From $16 per user per month |
| Team | From $54 per user per month |
| Ultra | $200 per user per month |
| Enterprise | Custom |

The core is open source under MIT, with paid cloud workspaces metered in GB-hours and a shared team pool.

Why it matters:

Paradev shows that a free tier can coexist with a $50–$200 per-seat paid tier when the paid value is operational convenience, such as cloud workspaces, team pooling, and remote hosts.

The paid value is not core functionality.

---

## 2. Adjacent AI SDLC and Agent-Organization Platforms

These products monetize governance and multi-repo coordination rather than raw code generation.

Their pricing is useful as a ceiling reference.

### 2.1 Acidni AI SDO

Acidni positions itself as an AI Software Development Organization that adds governance, agent orchestration, and SDLC workflow automation across GitHub repositories.

Pricing is flat-rate with metered overage:

| Plan | Price | Included |
|---|---:|---|
| Solo | $199/month | 1 user, 5 agents, 3 repositories |
| Team | $349/month | 25 users, 50 agents, 20 repositories |
| Business | $499/month | 100 users, 100 agents, 100 repositories |
| Enterprise | $999/month | 500 users, 200 agents, 500 repositories |

Overages are charged per extra user, per extra repository, and per 1K API calls.

Why it matters:

Acidni validates that buyers will pay for governance and multi-repo coordination.

It also shows that repository count and agent count are viable pricing dimensions.

It also shows the risk of capacity-tiered pricing: the jump from Solo to Team is steep and can discourage small teams.

`super-agent-brain` should avoid hard repository caps in the entry paid tier.

---

### 2.2 Zencoder

Zencoder prices per user:

| Plan | Price |
|---|---:|
| Pro | $45 per user per month |
| Pro Plus | $95 per user per month |
| Pro Max | $195 per user per month |
| Enterprise | Custom |

Multi-repository indexing is explicitly a Pro Plus and above feature.

Enterprise adds unlimited multi-repository indexing and private deployment.

Why it matters:

Zencoder demonstrates that multi-repository capability itself is a monetizable feature boundary.

For `super-agent-brain`, multi-repo orchestration should be in the paid Team Cloud tier, while single-repo orchestration can remain free.

---

## 3. Open-Core Reference: OpenHands

OpenHands is the cleanest reference for how to package an open-source agent platform commercially.

Key characteristics:

- Open source under MIT.
- Self-hosted free for individual use.
- Teams plan at $500 per month for up to 10 users, plus $50 per extra seat.
- Self-hosted Teams plan includes a 30-day trial, SSO, RBAC, and budget controls.
- Enterprise is quote-only with unlimited users, an enterprise agreement, and a customer success manager.
- Model inference is not included; it is billed through the user’s own provider key or subscription.

Why it matters:

OpenHands proves that self-hosted paid tiers can work.

It also proves that not bundling model inference keeps the vendor’s cost structure clean.

`super-agent-brain` should similarly keep model costs on the user’s side, via BYOK, and monetize the orchestration and governance layer.

---

## 4. Business-Model Comparison Table

| Product | Model | Entry Paid Price | Team Price | Enterprise | Repository / Agent Limits |
|---|---|---|---:|---|---|---|
| Tembo | Per-user plus usage allowance | $60/month for 5 users | $200/month for 10 users | Custom, self-hosted VPC | Usage-based |
| ai-sdlc | Open-core plus active-agent pricing | $49 per active agent per month | Same | $199 per active agent per month | Multi-repo in Team Cloud, up to 25 repositories |
| Paradev | Per-seat workspace | $16 per user per month | $54 per user per month | Custom | Free unlimited local; cloud metered |
| Acidni | Capacity tier plus overage | $199/month Solo | $349/month Team | $999/month | 3 repositories to 500 repositories |
| Zencoder | Per-user tier | $45 per user per month | $95 per user per month | Custom | Multi-repo is a paid feature |
| OpenHands | Open-core plus self-hosted teams | None | $500/month for 10 users | Quote-only | Session caps, not repository caps |

---

## 5. What to Copy

### 5.1 Open-core with a genuinely useful free tier

The ai-sdlc and OpenHands models both insist that the community edition must be useful enough to build trust.

It should not be a crippled trial.

### 5.2 Per-agent or per-seat pricing, not per-repository caps

Tembo, Paradev, and ai-sdlc all avoid hard repository limits in the entry paid tier.

This keeps small multi-repo teams from being priced out.

### 5.3 Multi-repo orchestration as the paid boundary

Zencoder makes multi-repo indexing a paid feature.

`super-agent-brain` should make cross-repo orchestration the core value of Team Cloud while keeping single-repo orchestration free.

### 5.4 BYOK and model costs on the user

OpenHands and Paradev both leave model inference to the user’s own keys or subscriptions.

This keeps the vendor’s gross margin clean and avoids competing with model providers.

### 5.5 A design-partner-driven enterprise tier

ai-sdlc and OpenHands both keep Enterprise quote-only or annual-commitment.

This avoids publishing a price that scares away mid-market teams before the product is proven.

---

## 6. What to Avoid

### 6.1 Hard repository caps in the entry tier

Acidni’s Solo plan is limited to three repositories.

That is too restrictive for the multi-repo ICP of `super-agent-brain`.

### 6.2 Bundling model inference

This compresses margins and creates pricing complexity that a solo builder cannot sustain.

### 6.3 Charging for idle seats

The ai-sdlc “active agent” definition is the right principle:

> Charge for agents that execute work, not seats that sit unused.

### 6.4 Pure SaaS with no self-hosted option

The open-core evidence from OpenHands and the broader developer-tools pattern shows that self-hosted free adoption is the distribution engine.

A hosted-only model would lose the trust-building advantage of the existing repository.

---

## 7. Bottom Line

The closest business-model template for `super-agent-brain` is:

- **ai-sdlc’s open-core plus active-agent pricing** as the primary template.
- **Tembo’s per-user and usage team tier** as the hosted reference.
- **Zencoder’s multi-repo upsell** as the feature boundary.
- **OpenHands’ BYOK plus self-hosted paid tier** as the cost-structure model.

The market has already validated that teams will pay:

> $45–$200 per user or per active agent per month

for orchestration and governance on top of the coding agents they already use.

`super-agent-brain` should:

1. Position Team Cloud at the $49 per active agent per month anchor.
2. Keep the Community edition genuinely useful under Apache 2.0.
3. Use the design-partner path to build the before/after evidence that none of these competitors has fully published yet.