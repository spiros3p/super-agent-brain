# Epic: Productize super-agent-brain (v0.1.0)

Status: complete pending owner merge + tag (S1-S11 merged into epic, QA clean-clone green, CHANGELOG promoted; epic→main PR open for owner).
Branch: `epic/productize`. Feature branches PR into this branch; one final
epic→main PR for owner review + merge. Agent never merges epic→main, never tags.

## Owner decisions (grilling round 1, 2026-12-27)

1. **License**: keep `MITNC-1.0`. No license change this epic. Rationale
   recorded as ADR in S1 (next free ADR number at that time); IDEA-028
   closes as decided-keep on that step's INDEX refresh.
2. **Version source**: plain `VERSION` file + brain-native check. No
   `package.json` introduced.
3. **Scope**: S1–S11 in; Python parity (IDEA-015), commands
   layer (IDEA-031), `decide` skill (IDEA-030) deferred post-v0.1.0.
4. **CLI name**: `sabo` (Super Agent Brain Orchestrating) — wrapper
   `sabo init|doctor|demo|version|help`. Not `super-agent`.
5. **Demo**: offline deterministic fixture default (zero keys/network,
   <60s); live-harness mode documented opt-in only, never in CI.
6. **Pricing/publication**: no pricing this epic, no publication of this
   work yet. S12 (packaging/pricing docs) deferred entirely; zero-pricing
   `docs/PRODUCT.md` rides S9;
   no pricing numbers in public docs. Revisit only on owner say-so.
7. **Tag authority**: owner merges epic→main and creates annotated
   `v0.1.0` tag + GitHub Release. Agents never tag, never push main.

## Owner decisions (grilling round 2, 2026-12-27)

1. **Install**: clone-local `./scripts/sabo` + optional documented
   `~/bin` symlink. No installer script.
2. **Demo fixtures**: two tiny repos (markdown site + Python CLI with
   planted bug); scripted loop intake → preflight → dispatch (stubbed)
   → review → release guard; offline CI. Live mode opt-in docs only.
3. **Merge mechanics**: agent merges feature PRs into `epic/productize`
   after reviewer PASS (`gh`, verdict on PR). Owner merges epic→main only.
4. **Tag shape**: single stable annotated `v0.1.0`, owner-created after
   epic merge. No rc tags. `VERSION` = `0.1.0` from S1; CHANGELOG
   carries Unreleased section until final.
5. **`sabo init` safety**: writes only `workspace.conf` + `.gitignore`
   in target, `.bak` backup before overwrite, idempotent, `--dry-run`
   prints plan only. No prompts non-interactive.
6. **Positioning doc**: public `docs/PRODUCT.md` (ICP/non-goals/
   differentiation, zero pricing) rides S9. Pricing docs stay deferred.
7. **Pricing**: none this epic (owner: stick to no pricing).

## Goal

Ship **super-agent-brain v0.1.0 Community** as a self-hosted, no-UI/no-service
product: a stranger clones the repo → `./scripts/sabo init|doctor|demo|version`
→ sees a deterministic offline multi-repo orchestration loop pass in ≤60s.
Repo gains product front door, versioning + single stable release tag,
trust files (CHANGELOG/CONTRIBUTING/SECURITY), provenance, and green quality
CI. No pricing this epic (owner decision 6); hosted tiers are out of scope.

## Done when (measurable)

- `VERSION` = `0.1.0` from S1; final state: `CHANGELOG.md` top heading
  `0.1.0` + date (promoted from `[Unreleased]` in step F; version check
  allows `[Unreleased]` until then); single annotated tag `v0.1.0` on main
  after owner merges epic PR (owner creates tag).
- Exists: `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`,
  `docs/RELEASING.md`, `docs/PRODUCT.md`, brain-native version check,
  README CI badge.
- `./scripts/sabo doctor` exits 0 on clean fixture, nonzero with named
  missing binary/config; human table + `--json`; harness version pins
  checked; no network by default. `./scripts/sabo version` prints `0.1.0`.
- `./scripts/sabo init --non-interactive` on clean temp workspace: detects
  fixture repos, writes only `workspace.conf` + `.gitignore` entries,
  `.bak` backup before overwrite, zero prompts, idempotent; `--dry-run`
  prints plan, writes nothing (tested).
- `./scripts/sabo demo` runs `examples/demo-platform/` offline
  (no keys/network) <60s in CI.
- License decision recorded in `DECISIONS/` (ADR-012); `LICENSE`/README consistent.
- `run-tests.sh`: auto-discovery, per-suite timeout, duration table; all
  suites + shellcheck + `bash -n` green in CI; remaining entry scripts
  strict-mode (`set -euo pipefail` + ERR trap, identity five first).
- README: quickstart is clone → `./scripts/sabo doctor` → `./scripts/sabo demo`
  → `./scripts/sabo init` → SETUP; every claim maps to a guard/test/check or
  roadmap marker; `CLAUDE.md`/`CODEX.md` one-liners exist.

## Steps (each = one feature PR into `epic/productize`)

| # | Step | Size | INDEX | Depends |
|---|---|---|---|---|
| S0 | Owner decisions (grilling, no PR): license, pricing publish, version source, CLI/install, demo scope, tag authority | — | 028, 029 | — |
| S1 | Versioning baseline: `VERSION` (=0.1.0), `CHANGELOG.md` `[Unreleased]`, `docs/RELEASING.md`, `CONTRIBUTING.md`, `SECURITY.md`, brain-native version check (release-guard needs package.json — does not fit this repo; check allows `[Unreleased]` top until F), issue/PR templates, README badge, license-keep ADR-012 + INDEX IDEA-028 close | M | 017 (+gap) | S0 |
| S2 | Provenance + lineage: missing vendored-skill rows, orphan `productivity-LICENSE` fix, ADR-013 lineage; INDEX: fix IDEA-005 ADR wording (012→013 lineage) | S/M | 005 | S1 |
| S3 | Doctor + harness version pins in `workspace.conf` | M | 018 (doctor), 052 | S0 |
| S4 | Verified-minimal profile (every lane = dsh model + fallback chains) + `ALLOW_NETWORK=1` probe in check-model-routing | M | 036, 018 §5.2 | S3 |
| S5 | Non-interactive init (writes only `workspace.conf` + `.gitignore`, `.bak` backup, idempotent, `--dry-run`, zero prompts) + bootstrap upgrade (clone/fetch → doctor → config → next prompt) | M | 018 (rest) | S3 |
| S6 | Demo platform: `examples/demo-platform/` two-repo fixture, offline loop CI test | M/L | 019 | S3 |
| S7 | `sabo` CLI wrapper (`init\|doctor\|demo\|version\|help`); install = clone-local `./scripts/sabo` + optional documented `~/bin` symlink, no installer script | S | gap (dh §2.1) | S3, S5, S6 |
| S8 | Runner hardening: discovery, timeout, duration table; strict-mode + ERR trap for remaining entry scripts. Bundled: strict-mode converts the same entry scripts the hardened runner exercises | S/M | 016 residual, 021 | S1 |
| S9 | Docs honesty: README front-door rewrite, `docs/PRODUCT.md` (ICP/non-goals/differentiation, zero pricing), claim→guard mapping, generated suite table (reads hardened runner), Mermaid loop diagram, `CLAUDE.md`/`CODEX.md` one-liners | S/M | 051, 016, 032, 019 §5.5 | S1, S2, S4, S6, S7, S8 |
| S10 | Hostile fixtures (corrupt/truncated/missing/oversized) in remote-exec fixtures + suite | S | 019 §4.5 | S2 |
| S11 | Skills-drift check U15 row + zero-token check (default-disabled, catalog-review PR) | S | 012 | S2 |
| S12 | ~~Product/packaging docs~~ **DEFERRED by owner decision 6** (no pricing) | S | 029 (docs) | S0 |
| F | Final: promote CHANGELOG `[Unreleased]` → `0.1.0` + date; epic→main PR (owner merges), owner annotated `v0.1.0` tag + GitHub Release | S | 017 | all |

Deferred post-v0.1.0 (frozen round-1 decision 3): Python parity (IDEA-015),
`.agents/commands/` layer (IDEA-031), `decide` skill (IDEA-030).

## Out of epic

Quota ladder (001-004), remote split (013), routing-lib (006), generate
model configs (014), state self-audit (007), digest facts (008/010), ADR
checker (011), remote second seat (009, owner decision), inbound triggers
(037), runtime facts (038), setup hooks (033), incident triage (034), brief
sections (035), fleet telemetry (022), case study (023), evidence bundle
machinery (048), design-partner path (049), CHECKS default-enable (050 —
conflicted, owner-gated default stands). No UI, no services, no hosted code.

## Skills map (when/how)

| Skill | Use |
|---|---|
| `grilling` | S0 owner decisions, one round at a time; record answers in `DECISIONS/`/INDEX before dependent PRs |
| `ponytail` | Every build step: smallest complete change, reuse existing libs |
| `ponytail-review` | Every feature PR (external review; builder/reviewer family diversity — standing reviewer: DeepSeek session) |
| `executor-dispatch` | Per-step dispatch into epic branch; guard/preflight/PR footer gates |
| `ideas-intake` | Refresh INDEX per landed PR (delete implemented rows with proof) |
| `caveman` | Voice for all epic docs/PR text |
| `workspace-setup` | S5 reference: init parity with SETUP phases |
| `check-catalog-review` | S11 only: propose U15 row as PR; never flip defaults |
| `qa-only` | Pre-final: clean-clone report-only run of init/doctor/demo |
| `continuous-improvement` | Epic close: evidence, LESSONS, brain updates |

## Review protocol

Standing reviewer: DeepSeek session `ses_d4cf9b06effevIRGxSUcoSQfen`
(paid `opencode-go/deepseek-v4.1-flash#max`), same session whole epic.
Builder = Muse via build lane. Every step: build → reviewer verdict →
fix rounds → PR into `epic/productize` → merge after PASS (agent merges
feature→epic only). Final epic→main PR: owner reviews and merges.

## Risks

- Schedule: scope frozen (S0–S11 + F); risk is duration, not creep — step PRs stay small, demo (S6) is the only M/L.
- License decided (keep MITNC-1.0, ADR-012 in S1); pricing deferred (decision 6) — neither blocks S1+.
- Demo must not look fake: real guard scripts execute against fixtures; label offline fixture honestly.
- `init` writes must be idempotent/dry-run-safe (temp-fixture tests, no clobber).
- `release-guard.sh` is child-repo/npm-oriented; add brain-native check beside it, do not fake package files.
