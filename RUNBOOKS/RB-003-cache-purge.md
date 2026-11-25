# RB-003 - CDN / Cloudflare cache purge

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: stale content confirmed by checksum (rendered page differs from the deployed build in a way only cache could explain).
- **Preconditions**: CDN/Cloudflare zone identified; purge scope known and narrow (prefix or exact URL). Never `purge_everything`, never tag-only.
- **Steps**:
  1. Reproduce the staleness once (fetch + compare checksum).
  2. Purge via CDN API or dashboard for the narrowest scope: a prefix purge (scheme-less `host/path`) or an exact file URL. Never `purge_everything`.
  3. Re-fetch and compare checksum again.
- **Verification**: checksum matches the deployed build.
- **Rollback**: none needed (cache re-warms).
- **Limits**: `purge_everything` is forbidden (evicts every site in the zone). Prefix or exact-file purges only; max 5 narrow purges per day.
