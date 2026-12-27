# Epic: Productize super-agent-brain (v0.1.0)

Status: frozen after grilling rounds 1-2 (2026-12-27); reviewer alignment check pending, then S1.
Branch: `epic/productize`. Feature branches PR into this branch; one final
epic→main PR for owner review + merge. Agent never merges epic→main, never tags.

## Owner decisions (grilling round 1, 2026-12-27)

1. **License**: keep `MITNC-1.0`. No license change this epic. Rationale
   recorded as ADR in S1 (next free ADR number at that time); IDEA-028
   closes as decided-keep on that step's INDEX refresh.
2. **Version source**: plain `VERSION` file + brain-native check. No
   `package.json` introduced.
3. **Scope**: P0 steps + S9/S10 in; Python parity (IDEA-015), commands
   layer (IDEA-031), `decide` skill (IDEA-030) deferred post-v0.1.0.
4. **CLI name**: `sabo` (Super Agent Brain Orchestrating) — wrapper
   `sabo init|doctor|demo|version|help`. Not `super-agent`.
5. **Demo**: offline deterministic fixture default (zero keys/network,
   <60s); live-harness mode documented opt-in only, never in CI.
6. **Pricing/publication**: no pricing this epic, no publication of this
   work yet. S11 (PRODUCT/PACKAGING pricing docs) deferred entirely;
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
   differentiation, zero pricing) rides S8. Pricing docs stay deferred.
7. **Pricing**: none this epic (owner: stick to no pricing).

## Goal

Ship **super-agent-brain v0.1.0 Community** as a self-hosted, no-UI/no-service
product: a stranger clones the repo → one documented path runs
`init → doctor → demo` → sees a deterministic offline multi-repo orchestration
loop pass in ≤60s. Repo gains product front door, versioning + release tags,
trust files (CHANGELOG/CONTRIBUTING/SECURITY), provenance, and green quality
CI. No pricing/publication this epic (owner decision 6); hosted tiers are
out of scope entirely.

## Done when (measurable)

- `VERSION` = `0.1.0`; `CHANGELOG.md` top heading matches; annotated tag
  `v0.1.0` on main after owner merges epic PR (owner creates tag).
- Exists: `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`,
  `docs/RELEASING.md`, brain-native version check, README CI badge.
- `doctor` exits 0 on clean fixture, nonzero with named missing binary/config;
  human table + `--json`; harness version pins checked; no network by default.
- `init --non-interactive` on clean temp workspace: detects fixture repos,
  writes `workspace.conf` + `.gitignore` entries, zero prompts, idempotent.
- `demo` runs `examples/demo-platform/` offline (no keys/network) <60s in CI.
- License decision recorded in `DECISIONS/`; `LICENSE`/README consistent.
- `run-tests.sh`: auto-discovery, per-suite timeout, duration table; all
  suites + shellcheck + `bash -n` green in CI.
- README: quickstart is clone → doctor → demo → SETUP; every claim maps to a
  guard/test/check or roadmap marker; `CLAUDE.md`/`CODEX.md` one-liners exist.

## Steps (each = one feature PR into `epic/productize`)

| # | Step | Size | INDEX | Depends |
|---|---|---|---|---|
| S0 | Owner decisions (grilling, no PR): license, pricing publish, version source, CLI/install, demo scope, tag authority | — | 028, 029 | — |
| S1 | Versioning baseline: `VERSION`, `CHANGELOG.md` v0.1.0, `docs/RELEASING.md`, `CONTRIBUTING.md`, `SECURITY.md`, brain-native version check (release-guard needs package.json — does not fit this repo), issue/PR templates, README badge, license-keep ADR-012 + INDEX IDEA-028 close | M | 017 (+gap) | S0 |
| S2 | Provenance + lineage: missing vendored-skill rows, orphan `productivity-LICENSE` fix, ADR-013 lineage | S/M | 005 | S0 |
| S3 | Doctor + harness version pins in `workspace.conf` | M | 018 (doctor), 052 | S0 |
| S4 | Verified-minimal profile (every lane = dsh model + fallback chains) + `ALLOW_NETWORK=1` probe in check-model-routing | M | 036, 018 §5.2 | S3 |
| S5 | Non-interactive init + bootstrap upgrade (clone/fetch → doctor → config → next prompt) | M | 018 (rest) | S3 |
| S6 | Demo platform: `examples/demo-platform/` two-repo fixture, offline loop CI test | M/L | 019 | S3 |
| S7 | `sabo` CLI wrapper (`init\|doctor\|demo\|version\|help`) + one documented install path | S | gap (dh §2.1) | S3, S5, S6 |
| S8 | Docs honesty: README front-door rewrite, claim→guard mapping, generated suite table, Mermaid loop diagram, `CLAUDE.md`/`CODEX.md` one-liners | S/M | 051, 016, 032, 019 §5.5 | S1, S6, S7 |
| S9 | Runner hardening: discovery, timeout, duration table; strict-mode for remaining entry scripts | S/M | 016 residual, 021 | S1 |
| S10 | Hostile fixtures (corrupt/truncated/missing) + skills-drift check U15 (default-disabled, catalog-review PR) | S | 019 §4.5, 012 | S2 |
| S11 | ~~Product/packaging docs~~ **DEFERRED by owner decision 6** (no pricing, no publication yet) | S | 029 (docs) | S0 |
| F | Final: epic→main PR (owner merges), owner annotated `v0.1.0` tag + GitHub Release | S | 017 | all |

P1 candidates pending owner scope call (roundtable split): Python parity
(IDEA-015), `.agents/commands/` layer (IDEA-031), `decide` skill (IDEA-030).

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
| `check-catalog-review` | S10 only: propose U15 row as PR; never flip defaults |
| `qa-only` | Pre-final: clean-clone report-only run of init/doctor/demo |
| `continuous-improvement` | Epic close: evidence, LESSONS, brain updates |

## Review protocol

Standing reviewer: DeepSeek session `ses_d4cf9b06effevIRGxSUcoSQfen`
(paid `opencode-go/deepseek-v4.1-flash#max`), same session whole epic.
Builder = Muse via build lane. Every step: build → reviewer verdict →
fix rounds → PR into `epic/productize` → merge after PASS (agent merges
feature→epic only). Final epic→main PR: owner reviews and merges.

## Risks

- Scope: cut P1 (S9 strict-mode half, S10) if owner wants minimal v0.1.
- License/pricing delay blocks S1/S11 framing — ship code first, record keep-license rationale if undecided.
- Demo must not look fake: real guard scripts execute against fixtures; label offline fixture honestly.
- `init` writes must be idempotent/dry-run-safe (temp-fixture tests, no clobber).
- `release-guard.sh` is child-repo/npm-oriented; add brain-native check beside it, do not fake package files.
