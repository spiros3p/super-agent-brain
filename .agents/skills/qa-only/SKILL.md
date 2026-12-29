---
name: qa-only
description: Report-only QA. Explore surfaces and report reproducible bugs with evidence without editing code tests config or dependencies. Use for qa report only or test but do not fix.
license: MIT (see LICENSE)
---

# qa-only: Report-Only QA Testing

Workspace adaptation of `garrytan/gstack` `qa-only` (MIT, see `LICENSE`). The upstream gstack runtime preamble and helper binaries are removed; the report-only doctrine and evidence rules are kept. Source URL and commit are in `.agents/SKILL_SOURCES.md`.

## Hard boundary

- **Never fix anything.** Do not edit product code, tests, test config, dependencies, or tracked state; no commits, stashes, renames, deletions, or edit-then-restore.
- Write only the QA report and evidence files under the gitignored per-ticket state dir (default `.opencode-exec/runs/<queue_slug(repo)>__<ticket>/qa/<run-utc>/`). Never write into repo source paths.
- Code fixes are proposed for the `build` lane. Regression tests are proposed for the `tester` lane (with a value card below). Never call another skill or lane to fix during this run.
- Use dev/staging/preview targets only. Never mutate production data. Never print secrets; redact them from evidence and disclose the redaction.
- Accessibility is excluded by owner decision.

## Request parameters

| Parameter | Default | Override example |
|---|---|---|
| Target | infer from request or diff; ask if ambiguous | browser URL, API route, CLI command, webhook |
| Mode | full | `--quick`, `--regression <previous-report-or-baseline>` |
| Output dir | `.opencode-exec/runs/<queue_slug(repo)>__<ticket>/qa/` | `Output to /tmp/qa` |
| Scope | selected target or diff-scoped | `Focus on form error path` |
| Worst-case | off | probe worst-case data shapes in report-only mode |

On a feature branch without explicit scope: use diff-aware testing of changed and adjacent behavior. If both `--quick` and `--regression` are supplied, ask which one to run.

## Flow

1. **Select surfaces.** Browser surfaces (preview URL) and/or functional surfaces (CLI, API, jobs, webhooks) and/or static checks (SEO output, sitemap, JSON-LD, built HTML). Finish one surface before starting the next.
2. **Charter each behavior before probing.** Write into the report: contract (expected behavior), risk, entrypoint, isolation, exit condition, inputs/commands. No charter invented after the fact.
3. **Isolate.** Use a synthetic identity and test fixtures. Never request credentials in chat. Do not write fixtures into tracked files; scratch state lives in the owned report/evidence dir.
4. **Probe loop: one probe at a time.**
   - Capture exact command/request, exit code, stdout/stderr (redacted), URL, and screenshot path if browser.
   - If a probe fails, replay the exact same command/request from the same initial fixture state to confirm. Minimize only after confirmation.
   - Stop when scoped contracts are tested or blocked; record uncovered coverage and limits.
   - Before publishing a finding: classify the result as public/synthetic or sensitive. Retain exact evidence for public/synthetic; withhold sensitive values and disclose the limit.
5. **Classify findings.** Distinguish observed result, expected contract, and hypothesis. Never promote a hypothesis to a finding. One observation does not prove recurrence; a console error message does not prove an uncaught exception; missing page text does not prove an absent attribute. Probe the actual channel or mark unconfirmed.
6. **Report.** Write the report, then respond with its path plus verified coverage and limits.

## Finding rules

- Every finding has an ID (`F-01`), severity, surface, Observed, Expected, Evidence (probe command/result or screenshot link), Confirmation (replayed yes/no), and optional Hypothesis.
- Confirmed = observed and replayed on the same inputs. Otherwise mark unconfirmed.
- Proposed regression tests carry a value card:
  `Value: protects=<...>; fails_when=<...>; why_new=<...>; seam=<none|name>; no_claim=<...>`
- Do not propose a duplicate of existing coverage; extend existing tests instead.
- Missing prerequisites, timeouts, and refusals are reported as blocked/not-run, never pass.
- No learning-store, cache, or memory writes; keep notes in the report.

## Report skeleton

```markdown
# QA report - <target>
- Date (UTC) / commit / branch:
- Mode / scope / surfaces:
- Report dir / evidence dir:
- Probe budget / stop reason:

## Charters
| ID | Surface | Contract | Risk | Entrypoint | Isolation | Exit condition |

## Findings
### F-01 <severity>: <one factual sentence>
- Observed:
- Expected:
- Evidence:
- Confirmation:
- Hypothesis (optional):
- Proposed test: Value: protects=...; fails_when=...; why_new=...; seam=...; no_claim=...

## Coverage and limits
- Tested / unconfirmed / blocked / not run:
- Redactions and their replay limits:

## Cleanup
- Owned fixtures removed or kept paths:
```

## Surfaces cheat sheet

- **Browser:** Playwright against preview URL (noindex); screenshot each finding; collect console errors and failed requests; check forms without sending real mail; check primary-language completeness, language switching, canonical/hreflang/title/meta, and JSON-LD.
- **Functional:** run the native CLI/API command; capture exit code and output; for APIs use a test tenant/synthetic id; never write state into the repo.
- **Static:** build output inspection (sitemap.xml present and valid, robots/xml, hreflang alternates resolve, structured data parses).
