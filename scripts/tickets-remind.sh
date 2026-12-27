#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
exec python3 "$(dirname "$0")/tickets_remind.py" "$@"
