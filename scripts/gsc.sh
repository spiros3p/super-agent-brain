#!/usr/bin/env bash
# Google Search Console CLI for orchestrator + executor seats.
set -euo pipefail

CRED="$HOME/.config/opencode/gsc/service-account.json"
if [ -z "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] && [ -f "$CRED" ]; then
  export GOOGLE_APPLICATION_CREDENTIALS="$CRED"
fi
BIN="$HOME/.config/opencode/node_modules/.bin/gsc"

if [ ! -x "$BIN" ]; then
  echo "gsc missing. Install pinned CLI:" >&2
  echo '  npm install --prefix "$HOME/.config/opencode" @gsc-cli/cli@0.0.4' >&2
  exit 2
fi

exec "$BIN" "$@"
