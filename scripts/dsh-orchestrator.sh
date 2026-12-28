#!/usr/bin/env bash
# Start the dsh orchestrator seat at the platform root with the configured loop model.
# Keys are loaded from the opencode auth file; nothing is printed.
set -euo pipefail

# SEARXNG_URL is env-only: unset stays unset (no host-local default baked
# in); hosts with a search service export it in their shell environment.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
PROFILE="${DSH_PROFILE:-web}"
# PATH/env only: no hard-coded harness path fallback (audit-p0 A2).
DSH_BIN="${DSH_BIN:-$(command -v dsh || true)}"
[ -n "$DSH_BIN" ] || { echo "dsh-orchestrator: dsh not found in PATH" >&2; exit 4; }
PATCH="$ROOT/dsh/models/orchestrator.yml"
if [ "${1:-}" = "--fallback" ]; then
  PATCH="$ROOT/dsh/models/orchestrator-fallback.yml"
  shift
fi

PATCH_PROVIDER="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$PATCH" 2>/dev/null | head -n1 || true)"

load_key() {
  local name="$1" expr="$2" required="${3:-1}" current="${!1:-}" value
  if [ -n "$current" ]; then
    return 0
  fi
  if [ ! -r "$AUTH_FILE" ]; then
    if [ "$required" -eq 1 ]; then
      echo "dsh-orchestrator: cannot read $AUTH_FILE" >&2
      exit 4
    fi
    return 0
  fi
  value=$(jq -r "$expr // empty" "$AUTH_FILE")
  if [ -z "$value" ]; then
    if [ "$required" -eq 1 ]; then
      echo "dsh-orchestrator: no $name in $AUTH_FILE" >&2
      exit 4
    fi
    return 0
  fi
  export "$name=$value"
}

REQ_GO=0; REQ_NV=0
[ "$PATCH_PROVIDER" = "opencode-go" ] && REQ_GO=1
[ "$PATCH_PROVIDER" = "nvidia" ] && REQ_NV=1
load_key OPENCODE_GO_API_KEY '."opencode-go".key' "$REQ_GO"
load_key NVIDIA_API_KEY '.nvidia.key' "$REQ_NV"

cd "$ROOT"
exec "$DSH_BIN" --profile "$PROFILE" --patch "$PATCH" "$@"
