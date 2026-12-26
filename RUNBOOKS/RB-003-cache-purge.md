# RB-003 - CDN / Cloudflare cache purge

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: stale content confirmed by checksum (rendered page ≠ deployed build; only cache explains).
- **Preconditions**: identify CDN/Cloudflare zone; know narrow purge scope (prefix or exact URL). Never `purge_everything`, never tag-only purge.
- **Steps**:
  1. Reproduce staleness once: fetch + compare checksum.
  2. Purge via CDN API/dashboard, narrowest scope: prefix purge (scheme-less `host/path`) or exact file URL. Never `purge_everything`.
  3. Re-fetch, compare checksum again.
- **Verification**: checksum matches deployed build.
- **Rollback**: none needed (cache re-warms).
- **Limits**: `purge_everything` forbidden (evicts every site in zone). Prefix/exact-file purges only; max 5 narrow purges/day.
