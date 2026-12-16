---
name: webapp-testing
description: Playwright end-to-end testing for site forks. Use when adding or running e2e coverage for critical journeys forms language switching and SEO assertions.
license: Complete terms in LICENSE.txt
---

# Web Application Testing (Playwright e2e)

Workspace adaptation of `anthropics/skills` `webapp-testing`, narrowed to Playwright end-to-end tests for the tester lane. Source URL, commit, and license are in `.agents/SKILL_SOURCES.md`.

## Scope

- Tester role only (`--task-class test`, `tester`/`tester-fallback` lane). Tester owns tests, test config, fixtures, and snapshots (`.opencode-scope.json`).
- Default suite: slim, specific Playwright e2e only.
  - critical user journeys (navigation, core conversion action, primary CTA)
  - forms: fields, validation, success/failure paths, destinations (never send real mail)
  - primary-language completeness: no missing strings, no raw keys, nav/footer complete
  - language switching: locale routes, switcher behavior, hreflang alternates, persistence
  - SEO assertions: title, meta description, canonical, hreflang, `sitemap.xml`, JSON-LD schema
  - performance smoke: primary pages load under budget, no unexpected console errors
- Unit tests only when the ticket's stage spec justifies pure logic.
- Accessibility assertions are excluded by owner decision.
- Code bug -> report it; `build` fixes code, tests stay untouched.
- Suspected test bug -> evidence packet, orchestrator spawns an audits-lane second opinion; only an audit-confirmed test bug is edited by tester, recorded on the ticket/PR.
- Previews are noindex; assert `noindex` on preview when relevant.

## Runner

- Default: the repo's `@playwright/test` config (`playwright.config.*`) and `npx playwright test`.
- Test against the preview URL or local dev server; never run mutating tests against production.
- Screenshots, traces, and reports go to the gitignored per-ticket state dir, never committed.
- Do not install dependencies or change test config outside a stage-spec-approved tester ticket.

## Server helper (`scripts/with_server.py`)

Upstream helper that manages one or more local servers around a Playwright script. Always run `--help` first; treat it as a black-box script.

```bash
python scripts/with_server.py --help

# Single server
python scripts/with_server.py --server "npm run dev" --port 4321 -- python your_test.py

# Multiple servers
python scripts/with_server.py \
  --server "cd backend && python server.py" --port 3000 \
  --server "cd frontend && npm run dev" --port 4321 \
  -- python your_test.py
```

Minimal Python Playwright shape (when a Python e2e script is the right tool; TS tests use `@playwright/test`):

```python
from playwright.sync_api import sync_playwright

with sync_playwright() as p:
    browser = p.chromium.launch(headless=True)
    page = browser.new_page()
    page.goto("http://localhost:4321")
    page.wait_for_load_state("networkidle")
    # actions and assertions here
    browser.close()
```

## Patterns

- Always launch headless Chromium.
- Reconnaissance-then-action: wait for `networkidle` before inspecting a dynamic DOM; inspect rendered state (screenshot/DOM/accessibility roles) before choosing selectors.
- Prefer user-visible selectors: role, label, text, or stable `data-testid`. Avoid brittle CSS chains.
- Wait for specific state (`expect(locator).toBeVisible()`, URL change), not fixed sleeps.
- Close browsers/contexts when done.
- Capture console errors and failed network requests; fail on unexpected ones.
- SEO assertions: check rendered HTML meta/canonical/hreflang/JSON-LD and fetch `/sitemap.xml`; parse JSON-LD to prove it is valid.
- Intercept external mail/API calls; never send real email. Use stage-approved test destinations only.
- Tests are deterministic and order-independent; each test sets up its own fixture state.
- Assert locale routing and translated-string presence, not exact marketing copy, unless the stage spec pins copy.

## Pitfalls

- Do not inspect the DOM before `networkidle` on dynamic apps.
- Do not commit screenshots, traces, videos, or `test-results/`.
- Do not edit product source from a tester PR.
- Do not assert accessibility in the default suite (owner excluded it).
- Do not skip or delete a test to make a run green; skipped/deleted tests are counted and reported.
