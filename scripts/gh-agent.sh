#!/usr/bin/env bash
# Run gh as the dedicated agent machine user when gh-agent.env is configured,
# or fall back to the active gh auth session during initial setup.
# Token lives in gh-agent.env (0600); never printed.
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
# shellcheck source=env-lib.sh
. "$SCRIPT_DIR/env-lib.sh"
WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
ENV_FILE="${GH_AGENT_ENV:-$HOME/.config/$WORKSPACE_SLUG/gh-agent.env}"
if [ -f "$ENV_FILE" ]; then
  load_env_file "$ENV_FILE" || exit 1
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
