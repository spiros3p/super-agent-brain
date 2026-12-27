# Security policy

## Supported versions

Pre-1.0: fixes land on `main` (and the active epic branch when an epic is in flight). Other branches/tags unsupported until 1.0.

## Reporting a vulnerability

Report privately via [GitHub Security Advisories](https://github.com/spiros3p/super-agent-brain/security/advisories/new) (repo → Security → Advisories → New draft advisory). Never open a public issue for a vulnerability.

## Secret policy

- Never commit, print, or log API keys, passwords, or tokens (`AGENTS.md` hard rules).
- Briefs scanned pre-dispatch by `scripts/check-brief-secrets.sh`; owner holds secret creation/custody/rotation (ADR-011 §Governance).
