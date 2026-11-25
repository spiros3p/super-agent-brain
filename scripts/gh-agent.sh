#!/bin/sh
# Run gh as the dedicated agent machine user when gh-agent.env is configured,
# or fall back to the active gh auth session during initial setup.
# Token lives in gh-agent.env (0600); never printed.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(awk -F= '/^[[:space:]]*#[[:space:]]*WORKSPACE_SLUG=/{gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); if($2!="") print $2}' "$ROOT/scripts/workspace.conf" 2>/dev/null | tail -n1)}"
WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(basename "$ROOT")}"
ENV_FILE="${GH_AGENT_ENV:-$HOME/.config/$WORKSPACE_SLUG/gh-agent.env}"
if [ -f "$ENV_FILE" ]; then
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  if [ -z "${GH_TOKEN:-}" ]; then
    echo "GH_TOKEN is empty in $ENV_FILE" >&2
    exit 1
  fi
  export GH_TOKEN
elif [ "${GH_AGENT_REQUIRED:-0}" = "1" ]; then
  echo "missing $ENV_FILE" >&2
  exit 1
fi
exec gh "$@"
