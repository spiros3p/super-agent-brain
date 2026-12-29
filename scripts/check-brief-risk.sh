#!/usr/bin/env bash
# Classify a brief (stdin) by dangerous-shell / destructive-action risk.
# Usage: check-brief-risk.sh < stdin
#   No args: reads stdin. Any args or a TTY stdin is a usage error.
# Output: "risk: LOW|MED|HIGH" plus matched pattern names when MED/HIGH.
#   Never prints brief line content; prints pattern names only.
# Exit: 3 HIGH, 0 LOW or MED (level still printed), 2 usage/scanner error
#   (fail-closed, never LOW on error).
# Remote path (remote-opencode-exec.sh) runs this beside the secret scan
# at every prompt site (audit-p0 G5); HIGH needs a verified
# --owner-confirmation GitHub reference there too.
set -euo pipefail

fail_usage() { echo "check-brief-risk: FAIL: $*" >&2; exit 2; }

[ "$#" -eq 0 ] || fail_usage "usage: check-brief-risk.sh < stdin (no args)"
[ ! -t 0 ] || fail_usage "no stdin brief and stdin is a TTY; pipe a brief"

# Command-position anchor: line start (optional leading whitespace, optional
# list marker (-, *, + or N.), optional opening backtick/quote), or after
# ; | & ` ( ) " ' — so prose mentioning a dangerous word mid-sentence does
# not false-HIGH, while markdown-formatted commands (bullets, numbered,
# indented, inline code) do match.
SQ="'"
A="(^[[:space:]]*([-+*]|[0-9]+\.)?[[:space:]]*[\`\"${SQ}]?|[;|&()\`\"${SQ}][[:space:]]*)"
# Terminator after a final token: whitespace, closing backtick/quote/
# punctuation, or end of line (not only space-or-end).
T="([[:space:]\`\"${SQ}.,;:)]|\$)"

# shellcheck disable=SC2034 # used via collect() nameref indirection by name
HIGH_PATTERNS=(
  "${A}(curl|wget)[^|;]*\|[[:space:]]*(sudo[[:space:]]+)?(ba)?sh${T}[^|;]*@@pipe_to_shell"
  "${A}rm[[:space:]]+(-[a-zA-Z]*[rf][a-zA-Z]*[[:space:]]+)+(/${T}|/\*|~|\.|~\/|\$HOME)@@rm_rf_root"
  "${A}rm[[:space:]]+((--recursive[[:space:]]+--force[[:space:]]+)|(--force[[:space:]]+--recursive[[:space:]]+))(/${T}|/\*|~|\.|~\/|\$HOME)@@rm_recursive_force_root"
  "${A}git[[:space:]]+push([[:space:]][^|;]*)?(--force(-with-lease)?${T}|[[:space:]]-[a-zA-Z]*f${T})@@git_force_push"
  "${A}chmod[[:space:]]+(-[a-zA-Z]+[[:space:]]+)*777${T}[^|;]*@@chmod_777"
  "${A}sudo[[:space:]]+[^|;]+@@sudo_command"
  "${A}dd[[:space:]][^|;]*if=[^|;]+@@dd_if"
  "${A}mkfs(\.[a-zA-Z0-9]+)?[[:space:]]+[^|;]+@@mkfs"
  "${A}(shutdown|reboot|poweroff|halt)([[:space:]]+[^|;]*)?${T}[^|;]*@@power_command"
  "${A}(drop[[:space:]]+table|truncate[[:space:]]+table)${T}[^|;]*@@destructive_sql"
  "${A}drop[[:space:]]+database${T}[^|;]*@@drop_database"
  "${A}drop[[:space:]]+schema${T}[^|;]*@@drop_schema"
  "${A}(terraform|tofu)[[:space:]]+destroy${T}[^|;]*@@terraform_destroy"
)

# shellcheck disable=SC2034 # used via collect() nameref indirection by name
MED_PATTERNS=(
  "${A}git[[:space:]]+push${T}[^|;]*@@git_push"
  "${A}(curl|wget)[[:space:]]+[^|;]+@@download_command"
  "${A}(npm[[:space:]]+(install|ci)|pip3?[[:space:]]+install)${T}[^|;]*@@package_install"
  "${A}systemctl[[:space:]]+(stop|restart)${T}[^|;]*@@systemctl_stop_restart"
  "${A}(killall|kill)${T}[^|;]*@@kill_command"
  "${A}chmod[[:space:]]+[^|;]+@@chmod"
)

tmp="$(mktemp /tmp/check-brief-risk.XXXXXX)" || { echo "check-brief-risk: FAIL: no tmp" >&2; exit 2; }
chmod 600 "$tmp" 2>/dev/null || true
trap 'rm -f "$tmp"' EXIT
cat >"$tmp"

collect() { # $1=set-name array-name-ref via nameref; prints matched names, rc 2 on grep error
  local -n _pats="$1"
  local entry re name grep_rc=0
  for entry in "${_pats[@]}"; do
    re="${entry%%@@*}"; name="${entry##*@@}"
    if grep -a -i -E -q -e "$re" "$tmp"; then
      printf '%s ' "$name"
    else
      grep_rc=$?
      if [ "$grep_rc" -ge 2 ]; then
        echo "check-brief-risk: FAIL: grep error (exit $grep_rc); refusing to report LOW" >&2
        return 2
      fi
    fi
  done
  return 0
}

high_hits="$(collect HIGH_PATTERNS)" || exit 2
if [ -n "${high_hits//[[:space:]]/}" ]; then
  printf 'risk: HIGH (patterns: %s)\n' "${high_hits% }"
  exit 3
fi

med_hits="$(collect MED_PATTERNS)" || exit 2
if [ -n "${med_hits//[[:space:]]/}" ]; then
  printf 'risk: MED (patterns: %s)\n' "${med_hits% }"
  exit 0
fi

echo "risk: LOW"
exit 0
