#!/usr/bin/env bash
# secret-registry.sh - per-ticket secret registry + literal redaction.
# Usage:
#   secret-registry.sh add --ticket <t>
#     Reads ONE secret value from stdin (strip ONE trailing LF and one
#     preceding CR only). Row appended: ts_epoch<TAB>ticket<TAB>value.
#     Duplicate values for the same ticket are still appended (no dedupe
#     on write; redact dedupes before matching).
#   secret-registry.sh redact [--ticket <t>|--all]
#     stdin -> stdout. No flag = --all; --ticket restricts to that
#     ticket's rows. Missing registry = passthrough unchanged, exit 0.
#     Replacement is the literal "[REDACTED]" + its JSON-escaped form,
#     longest first, awk index()/substr only (never regex/glob on raw value); stage failure = empty stdout + exit 64.
#   secret-registry.sh encrypt
#     Migrate plaintext secrets.tsv -> secrets.tsv.enc (see below), then
#     remove the plaintext with rm. Idempotent no-op if only .enc exists;
#     "nothing to encrypt" pass if neither file exists. If BOTH plaintext
#     and .enc exist, dies 64 (never silently no-ops, never auto-deletes):
#     the operator must verify .enc decrypts, then rm plaintext manually.
#   secret-registry.sh rekey --keyfile <new-keyfile>
#     Decrypt with the current registry key, re-encrypt with the key
#     material read from <new-keyfile>, verify, pre-stage the new
#     keyfile temp (0600) in the key dir and back up the current .enc,
#     then swap .enc and install the keyfile. Any failure after staging
#     restores the backup .enc and stays on the old key (die 64).
# State dir: ${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec} (same as
# opencode-exec.sh); registry <state>/secrets.tsv, always mode 0600,
# flock-guarded append (secrets.lock sibling, in its sibling ledger pattern).
# Encrypted mode: if <state>/secrets.tsv.enc exists the registry is
# encrypted at rest (openssl enc AES-256-CBC, -pbkdf2 -iter 200000 -salt,
# pass via -pass file:<keyfile>, never argv; requires OpenSSL >= 1.1.1).
# Keyfile: ${XDG_CONFIG_HOME:-$HOME/.config}/<slug>/registry.key, slug via
# conf-lib workspace_slug mirroring gh-agent.env resolution (WORKSPACE_SLUG
# env wins). Keyfile creation is an OPERATOR action: this tool never
# creates it silently; missing keyfile/openssl in encrypted mode dies 64
# with creation instructions (add and redact alike). Without a .enc file
# the tool stays in plaintext legacy mode (existing behavior; WARN on
# stderr if openssl is absent). add decrypts to a mktemp under the flock,
# appends, re-encrypts to a temp, and atomically mv's over the .enc;
# redact decrypts to a temp and never writes plaintext to the registry
# path (decrypt failure = fail-closed die 64, empty stdout).
# NEVER prints secret values: stdout/stderr/errors carry counts/names only.
# KNOWN GAPS (honest threat model):
# - Encryption protects backups/copies of the state dir and accidental
#   inclusion of secrets.tsv.enc; it does NOT stop a same-UID attacker,
#   who can read the keyfile.
# - openssl enc is unauthenticated (no MAC): tampering yields garbage
#   plaintext (rows the parser skips) or a decrypt failure (fail-closed
#   die 64) -- there is no tamper detection guarantee.
# - Session storage at rest: opencode-exec.sh post-run sweep redacts text
#   transcripts/logs under the per-ticket state dir (*.txt *.md *.jsonl
#   *.log, --all, temp+mv) and the ticket dir is 0700; remaining gap =
#   sqlite/open session DB files (.db etc.) excluded from the sweep --
#   protected by 0700 dir + gitignored state ONLY, not content-redacted.
# - Plaintext legacy mode (no .enc) is the pre-B1 behavior: 0600 +
#   gitignored state ONLY; run `encrypt` to migrate (doctor WARNs).
set -Eeuo pipefail
trap 'echo "[ERR] line $LINENO: $BASH_COMMAND" >&2' ERR
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=conf-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/conf-lib.sh"
STATE="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
REG="$STATE/secrets.tsv"
REG_ENC="$STATE/secrets.tsv.enc"
LOCK="$STATE/secrets.lock"

TMP_A=""; TMP_B=""; TMP_C=""; TMP_D=""; TMP_E=""; TMP_F=""; TMP_G=""; TMP_H=""
cleanup() {
  [ -z "${TMP_A:-}" ] || rm -f "$TMP_A"
  [ -z "${TMP_B:-}" ] || rm -f "$TMP_B"
  [ -z "${TMP_C:-}" ] || rm -f "$TMP_C"
  [ -z "${TMP_D:-}" ] || rm -f "$TMP_D"
  [ -z "${TMP_E:-}" ] || rm -f "$TMP_E"
  [ -z "${TMP_F:-}" ] || rm -f "$TMP_F"
  [ -z "${TMP_G:-}" ] || rm -f "$TMP_G"
  [ -z "${TMP_H:-}" ] || rm -f "$TMP_H"
}
trap cleanup 0

die() { echo "secret-registry: $*" >&2; exit 64; }
registry_keyfile() { # stdout: <config-home>/<slug>/registry.key
  local _slug="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
  printf '%s/%s/registry.key' "${XDG_CONFIG_HOME:-$HOME/.config}" "$_slug"
}
die_enc_setup() { # <why> <keyfile>
  die "encrypted registry: $1; create the keyfile (operator action, tooling never creates it): mkdir -p \"$(dirname "$2")\" && openssl rand -hex 32 > \"$2\" && chmod 600 \"$2\" (requires openssl >= 1.1.1 for -pbkdf2)"
}
require_openssl_keyfile() { # <keyfile>
  command -v openssl >/dev/null 2>&1 || die_enc_setup "openssl missing on PATH" "$1"
  if [ ! -r "$1" ] || [ ! -s "$1" ]; then die_enc_setup "keyfile missing/unreadable/empty at $1" "$1"; fi
}
encrypt_file() { # <plain> <enc-out> <keyfile>
  openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -in "$1" -out "$2" -pass "file:$3" 2>/dev/null
}
decrypt_file() { # <enc-in> <plain-out> <keyfile>
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -salt -in "$1" -out "$2" -pass "file:$3" 2>/dev/null
}
lock_registry() {
  command -v flock >/dev/null 2>&1 || die "missing flock (util-linux): cannot lock secret registry"
  mkdir -p "$STATE" || die "cannot create state dir $STATE"
  exec 9>"$LOCK" || die "cannot open secrets lock"
  flock 9 || die "cannot lock secret registry"
}
row_count() { awk 'END{print NR+0}' "$1"; }
no_ctrl() { # <name> <value>: reject tab/CR/LF (TSV integrity)
  case "$2" in
    *"$(printf '\t')"*|*"$(printf '\r')"*|*"
"*) die "$1 must not contain tab, CR, or newline" ;;
  esac
}
last_hex() { tail -c 1 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n'; }
trim_last_byte() { # <file>: drop exactly its last byte
  _n="$(wc -c <"$1")"; _n=$((_n - 1))
  if [ "$_n" -le 0 ]; then : >"$1"; else head -c "$_n" "$1" >"$1.trim" && mv "$1.trim" "$1"; fi
}

cmd_add() {
  TICKET=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; TICKET="$2"; shift 2 ;;
      -h|--help) sed -n '2,56p' "$0"; exit 0 ;;
      *) die "unknown arg $1" ;;
    esac
  done
  [ -n "$TICKET" ] || die "--ticket is required"
  no_ctrl "ticket" "$TICKET"

  TMP_A="$(mktemp)" || die "cannot create temp file"
  cat >"$TMP_A"
  # Strip ONE trailing LF, then one preceding CR (CRLF line ending).
  if [ -s "$TMP_A" ] && [ "$(last_hex "$TMP_A")" = "0a" ]; then trim_last_byte "$TMP_A"; fi
  if [ -s "$TMP_A" ] && [ "$(last_hex "$TMP_A")" = "0d" ]; then trim_last_byte "$TMP_A"; fi
  # Sentinel suffix so $(...) cannot strip meaningful trailing newlines:
  # a value still ending in LF/CR after the one-strip above must die below.
  VALUE="$(cat "$TMP_A"; printf 'x')"; VALUE="${VALUE%x}"
  rm -f "$TMP_A"; TMP_A=""
  [ -n "$VALUE" ] || die "secret value must be non-empty"
  [ "${#VALUE}" -ge 8 ] || die "secret value must be at least 8 characters"
  no_ctrl "secret value" "$VALUE"

  lock_registry
  if [ -f "$REG_ENC" ]; then
    KEYFILE_PATH="$(registry_keyfile)"
    require_openssl_keyfile "$KEYFILE_PATH"
    TMP_F="$(mktemp "$STATE/.secrets-enc.XXXXXX")" || die "cannot create temp file"
    decrypt_file "$REG_ENC" "$TMP_F" "$KEYFILE_PATH" || die "cannot decrypt encrypted registry (keyfile $KEYFILE_PATH); registry unchanged"
    printf '%s\t%s\t%s\n' "$(date +%s)" "$TICKET" "$VALUE" >>"$TMP_F" || die "cannot append to secret registry"
    _count="$(row_count "$TMP_F")"
    TMP_G="$(mktemp "$STATE/.secrets-enc.XXXXXX")" || die "cannot create temp file"
    encrypt_file "$TMP_F" "$TMP_G" "$KEYFILE_PATH" || die "cannot encrypt secret registry; registry unchanged"
    chmod 0600 "$TMP_G" || die "cannot chmod secret registry"
    mv "$TMP_G" "$REG_ENC" || die "cannot install encrypted secret registry"
    TMP_G=""
    chmod 0600 "$REG_ENC" || die "cannot chmod secret registry"
    rm -f "$TMP_F"; TMP_F=""
    echo "secret-registry: added secret for ticket $TICKET (registry rows: $_count)" >&2
    return 0
  fi
  # Plaintext legacy mode: works without openssl, but say so loudly.
  command -v openssl >/dev/null 2>&1 || echo "secret-registry: WARN: openssl not found; registry stays plaintext (run 'secret-registry.sh encrypt' with openssl >= 1.1.1 installed to encrypt it)" >&2
  # Tighten BEFORE any append (umask 077 covers only new files): a
  # pre-existing loose-mode registry is 0600 before a secret lands in it.
  touch "$REG" || die "cannot create secret registry"
  chmod 0600 "$REG" || die "cannot chmod secret registry"
  printf '%s\t%s\t%s\n' "$(date +%s)" "$TICKET" "$VALUE" >>"$REG" || die "cannot append to secret registry"
  chmod 0600 "$REG" || die "cannot chmod secret registry"
  _count="$(row_count "$REG")"
  echo "secret-registry: added secret for ticket $TICKET (registry rows: $_count)" >&2
}

cmd_redact() {
  FILTER=""; ALL=0; SAW_TICKET=0; SAW_ALL=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; FILTER="$2"; SAW_TICKET=1; shift 2 ;;
      --all) ALL=1; SAW_ALL=1; shift ;;
      -h|--help) sed -n '2,56p' "$0"; exit 0 ;;
      *) die "unknown arg $1" ;;
    esac
  done
  if [ "$SAW_TICKET" = "1" ] && [ "$SAW_ALL" = "1" ]; then die "use only one of --ticket or --all"; fi
  if [ "$SAW_TICKET" = "0" ] && [ "$SAW_ALL" = "0" ]; then ALL=1; fi
  # Missing registry = passthrough, detected explicitly BEFORE the
  # pipeline: empty stage output must never be read as "no rows".
  # Encrypted mode (.enc present) decrypts to a temp under the 077 umask;
  # plaintext is NEVER written to the registry path. Any crypto failure
  # dies 64 fail-closed (nothing reaches stdout).
  REG_SRC=""
  if [ -f "$REG_ENC" ]; then
    KEYFILE_PATH="$(registry_keyfile)"
    require_openssl_keyfile "$KEYFILE_PATH"
    TMP_F="$(mktemp "$STATE/.secrets-dec.XXXXXX")" || die "cannot create temp file"
    decrypt_file "$REG_ENC" "$TMP_F" "$KEYFILE_PATH" || die "redact failed: cannot decrypt encrypted registry"
    REG_SRC="$TMP_F"
  elif [ -f "$REG" ]; then
    command -v openssl >/dev/null 2>&1 || echo "secret-registry: WARN: openssl not found; registry is plaintext" >&2
    REG_SRC="$REG"
  else
    cat; exit 0
  fi

  # Deduped matching values, longest first (overlap-safe). sh has no
  # pipefail, so run awk|sort|cut as sequential stages to temp files,
  # checking each rc: any stage failure dies 64 with nothing written to
  # stdout (fail closed; error carries no values).
  TMP_A="$(mktemp)" || die "cannot create temp file"
  TMP_B="$(mktemp)" || die "cannot create temp file"
  TMP_D="$(mktemp)" || die "cannot create temp file"
  TMP_E="$(mktemp)" || die "cannot create temp file"
  awk -F'\t' -v t="$FILTER" -v all="$ALL" '
    function json_escape(s,   out, i, c, k, code) {
      out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\") out = out "\\\\"
        else if (c == "\"") out = out "\\\""
        else if (c == "\n") out = out "\\n"
        else if (c == "\r") out = out "\\r"
        else if (c == "\t") out = out "\\t"
        else if (c < " ") {
          code = 0
          for (k = 1; k < 32; k++) if (sprintf("%c", k) == c) { code = k; break }
          out = out sprintf("\\u%04x", code)
        } else out = out c
      }
      return out
    }
    function emit(v) {
      if (!(v in seen)) { seen[v] = 1; print length(v) "\t" v }
    }
    NF >= 3 && (all == "1" || $2 == t) {
      v = $3
      emit(v)
      e = json_escape(v)
      if (e != v) emit(e)
    }' "$REG_SRC" >"$TMP_D" || die "redact failed: registry scan stage"
  sort -t "$(printf '\t')" -k1,1nr "$TMP_D" >"$TMP_E" || die "redact failed: sort stage"
  cut -f2- "$TMP_E" >"$TMP_A" || die "redact failed: cut stage"
  if [ ! -s "$TMP_A" ]; then cat; exit 0; fi

  TMP_C="$(mktemp)" || die "cannot create temp file"
  cat >"$TMP_C" || die "redact failed: cannot read input"
  HAVE_NL=1
  if [ -s "$TMP_C" ] && [ "$(last_hex "$TMP_C")" != "0a" ]; then HAVE_NL=0; fi
  awk -v sf="$TMP_A" '
    BEGIN {
      n = 0
      while ((getline s < sf) > 0) { if (s != "") { n++; sec[n] = s } }
      close(sf)
    }
    {
      line = $0
      for (i = 1; i <= n; i++) {
        s = sec[i]; out = ""
        while ((p = index(line, s)) > 0) {
          out = out substr(line, 1, p - 1) "[REDACTED]"
          line = substr(line, p + length(s))
        }
        line = out line
      }
      print line
    }' "$TMP_C" >"$TMP_B" || die "redact failed: substitution stage"
  # awk always terminates each printed line; drop the added byte when the
  # input had no final newline so its presence/absence is preserved.
  if [ "$HAVE_NL" = "0" ] && [ -s "$TMP_B" ]; then trim_last_byte "$TMP_B" || die "redact failed: trim stage"; fi
  cat "$TMP_B" || die "redact failed: cannot write output"
}

both_present_die() { # loud trap (never silent no-op, never auto-delete)
  die "both plaintext and encrypted registry exist ($REG and $REG_ENC); verify .enc decrypts (redact smoke list) then rm plaintext manually"
}

cmd_encrypt() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) sed -n '2,56p' "$0"; exit 0 ;;
      *) die "unknown arg $1" ;;
    esac
  done
  if [ -f "$REG_ENC" ] && [ -f "$REG" ]; then both_present_die; fi
  if [ -f "$REG_ENC" ]; then
    echo "secret-registry: already encrypted ($REG_ENC); nothing to do" >&2
    return 0
  fi
  if [ ! -f "$REG" ]; then
    echo "secret-registry: nothing to encrypt (no plaintext registry at $REG)" >&2
    return 0
  fi
  lock_registry
  if [ -f "$REG_ENC" ] && [ -f "$REG" ]; then both_present_die; fi
  if [ -f "$REG_ENC" ]; then
    echo "secret-registry: already encrypted ($REG_ENC); nothing to do" >&2
    return 0
  fi
  [ -f "$REG" ] || { echo "secret-registry: nothing to encrypt (no plaintext registry at $REG)" >&2; return 0; }
  KEYFILE_PATH="$(registry_keyfile)"
  require_openssl_keyfile "$KEYFILE_PATH"
  _before="$(row_count "$REG")"
  TMP_F="$(mktemp "$STATE/.secrets-enc.XXXXXX")" || die "cannot create temp file"
  TMP_G="$(mktemp "$STATE/.secrets-dec.XXXXXX")" || die "cannot create temp file"
  encrypt_file "$REG" "$TMP_F" "$KEYFILE_PATH" || die "encrypt failed: cannot encrypt registry; plaintext registry kept"
  chmod 0600 "$TMP_F" || die "cannot chmod encrypted registry"
  decrypt_file "$TMP_F" "$TMP_G" "$KEYFILE_PATH" || die "encrypt verify failed: cannot decrypt; plaintext registry kept"
  _after="$(row_count "$TMP_G")"
  if [ "$_before" != "$_after" ] || ! cmp -s "$REG" "$TMP_G"; then
    die "encrypt verify failed (row count/content mismatch); plaintext registry kept"
  fi
  rm -f "$TMP_G"; TMP_G=""
  mv "$TMP_F" "$REG_ENC" || die "encrypt failed: cannot install encrypted registry; plaintext registry kept"
  TMP_F=""
  chmod 0600 "$REG_ENC" || die "cannot chmod encrypted registry"
  rm -f "$REG" || die "encrypted registry installed but plaintext $REG could not be removed; remove it manually"
  echo "secret-registry: encrypted registry ($_before rows) to $REG_ENC; removed plaintext $REG with rm (unlink: blocks may remain until overwritten)" >&2
}

rekey_restore_die() { # <msg>: restore backup .enc (TMP_H), drop staged key (TMP_D), die 64
  if [ -n "${TMP_H:-}" ] && [ -f "$TMP_H" ]; then
    mv "$TMP_H" "$REG_ENC" 2>/dev/null || cp "$TMP_H" "$REG_ENC" 2>/dev/null || true
    TMP_H=""
    chmod 0600 "$REG_ENC" 2>/dev/null || true
  fi
  if [ -n "${TMP_D:-}" ]; then rm -f "$TMP_D"; TMP_D=""; fi
  die "$1; original encrypted registry and keyfile intact (backup restored)"
}

cmd_rekey() {
  NEW_KEYFILE=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --keyfile) [ $# -ge 2 ] || die "--keyfile needs a value"; NEW_KEYFILE="$2"; shift 2 ;;
      -h|--help) sed -n '2,56p' "$0"; exit 0 ;;
      *) die "unknown arg $1" ;;
    esac
  done
  [ -n "$NEW_KEYFILE" ] || die "--keyfile <new-keyfile> is required"
  [ -f "$REG_ENC" ] || die "rekey requires an encrypted registry ($REG_ENC); run 'encrypt' first"
  if [ ! -r "$NEW_KEYFILE" ] || [ ! -s "$NEW_KEYFILE" ]; then die "new keyfile missing/unreadable/empty: $NEW_KEYFILE"; fi
  KEYFILE_PATH="$(registry_keyfile)"
  lock_registry
  [ -f "$REG_ENC" ] || die "rekey requires an encrypted registry ($REG_ENC); run 'encrypt' first"
  require_openssl_keyfile "$KEYFILE_PATH"
  TMP_F="$(mktemp "$STATE/.secrets-dec.XXXXXX")" || die "cannot create temp file"
  TMP_G="$(mktemp "$STATE/.secrets-enc.XXXXXX")" || die "cannot create temp file"
  TMP_H="$(mktemp "$STATE/.secrets-dec.XXXXXX")" || die "cannot create temp file"
  decrypt_file "$REG_ENC" "$TMP_F" "$KEYFILE_PATH" || die "rekey failed: cannot decrypt with current keyfile; original encrypted registry intact"
  _before="$(row_count "$TMP_F")"
  encrypt_file "$TMP_F" "$TMP_G" "$NEW_KEYFILE" || die "rekey failed: cannot encrypt with new keyfile; original encrypted registry intact"
  chmod 0600 "$TMP_G" || die "cannot chmod encrypted registry"
  decrypt_file "$TMP_G" "$TMP_H" "$NEW_KEYFILE" || die "rekey verify failed: cannot decrypt with new keyfile; original encrypted registry intact"
  _after="$(row_count "$TMP_H")"
  if [ "$_before" != "$_after" ] || ! cmp -s "$TMP_F" "$TMP_H"; then
    die "rekey verify failed (row count/content mismatch); original encrypted registry intact"
  fi
  rm -f "$TMP_H"; TMP_H=""
  # Atomicity: back up the current .enc in the state dir (TMP_H), then
  # pre-stage the new keyfile temp in the key dir (TMP_D, write + 0600)
  # BEFORE swapping .enc. Any failure from here restores the backup .enc,
  # removes the staged key temp, and dies 64 with the old key untouched,
  # so the registry is never bricked (new-key ciphertext + old key).
  TMP_H="$(mktemp "$STATE/.secrets-backup.XXXXXX")" || die "rekey failed: cannot create backup temp; original encrypted registry intact"
  cp "$REG_ENC" "$TMP_H" || die "rekey failed: cannot back up current encrypted registry; original encrypted registry intact"
  chmod 0600 "$TMP_H" || die "rekey failed: cannot chmod backup temp; original encrypted registry intact"
  _keydir="$(dirname "$KEYFILE_PATH")"
  mkdir -p "$_keydir" || rekey_restore_die "rekey failed: cannot create keyfile dir $_keydir"
  TMP_D="$(mktemp "$_keydir/.registry.key.XXXXXX")" || rekey_restore_die "rekey failed: cannot write new keyfile temp in $_keydir"
  cat "$NEW_KEYFILE" >"$TMP_D" || rekey_restore_die "rekey failed: cannot write new keyfile temp in $_keydir"
  chmod 0600 "$TMP_D" || rekey_restore_die "rekey failed: cannot chmod staged new keyfile"
  mv "$TMP_G" "$REG_ENC" || rekey_restore_die "rekey failed: cannot install re-encrypted registry"
  TMP_G=""
  # No failable step after this mv (staged file is already 0600, mv
  # preserves mode): installing the key is the commit point.
  mv "$TMP_D" "$KEYFILE_PATH" || rekey_restore_die "rekey failed: cannot install new keyfile at $KEYFILE_PATH"
  TMP_D=""
  rm -f "$TMP_H"; TMP_H=""
  rm -f "$TMP_F"; TMP_F=""
  echo "secret-registry: rekeyed encrypted registry ($_before rows) to new keyfile $KEYFILE_PATH" >&2
}

[ "$#" -ge 1 ] || die "subcommand is required (add|redact|encrypt|rekey)"
SUB="$1"; shift
case "$SUB" in
  add) cmd_add "$@" ;;
  redact) cmd_redact "$@" ;;
  encrypt) cmd_encrypt "$@" ;;
  rekey) cmd_rekey "$@" ;;
  -h|--help) sed -n '2,56p' "$0"; exit 0 ;;
  *) die "unknown subcommand $SUB (want add|redact|encrypt|rekey)" ;;
esac
