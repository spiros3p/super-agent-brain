# Remote opencode runner (optional integration)

Offload `build` executor sessions to a remote LAN/tailnet runner via `scripts/remote-opencode-exec.sh` while keeping the local machine light.

## Configuration

- URL: `OPENCODE_RUNNER_URL` (default `http://127.0.0.1:4096` or set in `~/.config/<workspace-slug>/opencode-runner.env`).
- Auth: Basic `opencode` + password from `OPENCODE_RUNNER_PASSWORD` or `~/.config/<workspace-slug>/opencode-runner.env` (`chmod 600`).
- Password travels only via `curl -K -` stdin config (never in `argv` or logs).
- The remote runner holds its own `GITHUB_TOKEN`; local `GH_TOKEN` / `GITHUB_TOKEN` never leave the orchestrator machine.

## Commands

```sh
scripts/remote-opencode-exec.sh health
scripts/remote-opencode-exec.sh fetch <owner/repo> [ref] --model opencode-go/muse-spark-1.3-contributor
scripts/remote-opencode-exec.sh run <owner/repo> [ref] --ticket <short> --model opencode-go/muse-spark-1.3-contributor -- "<task>"
scripts/remote-opencode-exec.sh review-handoff <session-id> /workspace/<dir>
```

Rules:
- Remote is `build`-only (`build` / `build-fallback` lanes).
- Reviews always stay local (`scripts/opencode-exec.sh --lane review`).
- Run offline contract tests anytime with: `bash scripts/test-remote-opencode-exec.sh`.
