# Demo platform (offline, two tiny repos)

Deterministic quickstart loop with **no network, no API keys, no model
calls**. Two fixture templates live here as plain directories (not git
repos); the driver copies them into a temp workspace and `git init`s each.

| Fixture | Contents |
|---|---|
| `site/` | 3 markdown pages + `build.py` (stdlib-only markdown -> HTML into `dist/`) |
| `cli/` | wordcount CLI (`cli.py`) + in-repo `test_cli.py` (unittest). **Planted bug**: `count_lines` is off by one, so its tests fail until the demo fix applies. |

## What the demo shows (`bash scripts/demo.sh`)

7 steps, each echoed `[demo] step N/7 <name> (REAL|STUB)`:

1. **INIT (REAL)** — fixtures copied in as child repos, first commit each,
   then `scripts/init.sh --dir <tmpws>`; asserts `scripts/workspace.conf`.
2. **INTAKE (REAL)** — writes the cli-bug ticket brief file.
3. **PREFLIGHT (REAL)** — brief piped through `scripts/check-brief-secrets.sh`
   + `scripts/check-brief-risk.sh`; asserts clean / `risk: LOW`.
4. **DISPATCH (STUB)** — stubbed executor: one-line in-place fix of the
   planted bug. Tests asserted FAIL before the fix, PASS after. This is
   the only dishonest step, and it is labelled STUB everywhere.
5. **CRITIC (REAL git)** — fix committed in the `cli` repo; asserts the
   commit diff is non-empty and the tree is clean afterwards.
6. **SITE BUILD (REAL)** — `python3 site/build.py`; asserts `dist/*.html`
   exist and contain the page title.
7. **SUMMARY (REAL)** — all steps PASS + elapsed seconds.

Honesty labels: steps 1–3 and 5–7 run the real scripts/git/python in this
repo. Step 4 is stubbed (a driver inline edit stands in for a model
executor); live agent dispatch is out of scope for this demo.

## Run manually

```sh
bash scripts/demo.sh                  # temp workdir, cleaned on exit
bash scripts/demo.sh --keep-workdir   # keep temp workdir for debugging
bash scripts/demo.test.sh             # checks demo.sh twice (determinism)
```

Requires only `bash`, `python3` (stdlib), and `git`. Target: <60s.

## Manual fixture poking

```sh
cp -R examples/demo-platform/cli /tmp/demo-cli && cd /tmp/demo-cli
python3 -B -m unittest test_cli       # FAILS: planted off-by-one bug
# fix the count_lines line in cli.py, then:
python3 -B -m unittest test_cli       # passes
```
