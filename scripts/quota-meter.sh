#!/usr/bin/env bash
set -euo pipefail

AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
USAGE_URL="${OPENCODE_GO_USAGE_URL:-https://opencode.ai/zen/go/v1/usage}"
WARN="${QUOTA_WARN:-80}"
CRIT="${QUOTA_CRIT:-95}"
MODE="table"
CSV=""

usage() {
  printf '%s\n' \
    'Usage: quota-meter.sh [--json] [--csv FILE] [--warn PCT] [--crit PCT]' \
    '                      [--auth-file FILE] [--url URL]' \
    '' \
    'Reads the OpenCode Go usage endpoint and prints the 5h/week/month windows.' \
    'Exit: 0 below warn, 2 at/above warn, 3 at/above crit, 4 endpoint/key error.'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --json) MODE="json"; shift ;;
    --csv) CSV="${2:?--csv needs a path}"; shift 2 ;;
    --warn) WARN="${2:?--warn needs a percent}"; shift 2 ;;
    --crit) CRIT="${2:?--crit needs a percent}"; shift 2 ;;
    --auth-file) AUTH_FILE="${2:?--auth-file needs a path}"; shift 2 ;;
    --url) USAGE_URL="${2:?--url needs a URL}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "quota-meter: unknown argument: $1" >&2; usage >&2; exit 64 ;;
  esac
done

command -v jq >/dev/null 2>&1 || {
  echo "quota-meter: missing jq" >&2
  exit 4
}

KEY="${OPENCODE_GO_API_KEY:-}"
if [ -z "$KEY" ]; then
  if [ ! -r "$AUTH_FILE" ]; then
    echo "quota-meter: cannot read auth file: $AUTH_FILE" >&2
    exit 4
  fi
  KEY=$(jq -r '."opencode-go".key // empty' "$AUTH_FILE")
fi
if [ -z "$KEY" ]; then
  echo "quota-meter: no opencode-go credential" >&2
  exit 4
fi

# Keep the response in memory: the digest runs this script under a read-only
# sandbox, so a mktemp body file would be denied.
# Auth config via stdin (-K -): key never in curl argv (ps-visible otherwise).
# Escape \ and " for the quoted curl config value.
KEY_ESC="${KEY//\\/\\\\}"
KEY_ESC="${KEY_ESC//\"/\\\"}"
RESP=$(printf 'header = "Authorization: Bearer %s"\n' "$KEY_ESC" |
  curl -sS -w '\n%{http_code}' -K - \
    -H 'accept: application/json' \
    -H 'x-opencode-session: quota-meter' \
    "$USAGE_URL" || true)
STATUS=${RESP##*$'\n'}
BODY=${RESP%$'\n'*}

if [ "$STATUS" != "200" ]; then
  echo "quota-meter: usage endpoint returned HTTP $STATUS" >&2
  printf '%s\n' "$BODY" >&2
  exit 4
fi

if ! printf '%s' "$BODY" | jq -e '.usage' >/dev/null 2>&1; then
  echo "quota-meter: usage payload has no .usage" >&2
  exit 4
fi

if [ "$MODE" = "json" ]; then
  printf '%s\n' "$BODY" | jq .
else
  printf '%s' "$BODY" | jq -r '.usage | to_entries[] |
    [(if .key == "rolling" then "5h" elif .key == "weekly" then "week" elif .key == "monthly" then "month" else .key end),
     (.value.percent | tostring),
     (.value.resetsAt // "-"),
     (.value.status // "-")] | @tsv' |
  while IFS=$'\t' read -r window percent resets status; do
    printf '%-5s %3s%%  resets %-24s %s\n' "$window" "$percent" "$resets" "$status"
  done
fi

if [ -n "$CSV" ]; then
  if [ ! -s "$CSV" ]; then
    printf 'timestamp,window,percent,resets_at,status\n' >> "$CSV"
  fi
  STAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '%s' "$BODY" | jq -r --arg stamp "$STAMP" '.usage | to_entries[] |
    [$stamp, .key, (.value.percent | tostring), (.value.resetsAt // ""), (.value.status // "")] | @csv' >> "$CSV"
fi

MAX=$(printf '%s' "$BODY" | jq -r '[.usage[]?.percent | (tonumber? // 0)] | max // 0 | floor')
if [ "$MAX" -ge "$CRIT" ]; then
  exit 3
fi
if [ "$MAX" -ge "$WARN" ]; then
  exit 2
fi
exit 0
