# .agents/tools/ - Optional integrations

## SearXNG

If run private SearXNG metasearch instance (URL `$SEARXNG_URL` from env only, no default; if unset, no SearXNG URL is available — state unreachable and continue without web results), prefer in order:

1. **MCP search tools** (structured tool calls):
   - dsh: `mcp__searxng__searxng_web_search` (`{query}`) and `mcp__searxng__web_url_read` (`{url}`)
   - opencode: `searxng_searxng_web_search`, `searxng_web_url_read`, `searxng_searxng_search_suggestions`, `searxng_searxng_instance_info`
2. **`websearch` CLI**: `websearch "query" [-n 8] [-c general|news|it|science|files] [-t day|week|month|year] [--json]`
3. **Raw JSON API**: `curl -s "$SEARXNG_URL/search" --get --data-urlencode "q=QUERY" --data-urlencode "format=json"`

Rules:
- Ensure `format=json` enabled in SearXNG `settings.yml`.
- Never scrape Google/Bing/DDG HTML by hand.
- Cite source URLs used.
- If SearXNG unreachable, state clearly, continue without web results.

## Google Search Console

Use `scripts/gsc.sh`. Pinned CLI: `@gsc-cli/cli@0.0.4`.

### Access

- Auth: service-account JSON at `~/.config/opencode/gsc/service-account.json` (`chmod 600`) if present; else use gcloud ADC (`~/.config/gcloud/application_default_credentials.json`) or `GOOGLE_APPLICATION_CREDENTIALS`.
- Never commit, print, or log credentials.

### Install

```sh
npm install --prefix "$HOME/.config/opencode" @gsc-cli/cli@0.0.4
```

### Commands

```sh
scripts/gsc.sh doctor --format json
scripts/gsc.sh sites list --format json
scripts/gsc.sh config set defaultSite sc-domain:example.com
scripts/gsc.sh sitemaps submit https://example.com/sitemap.xml --format json
scripts/gsc.sh inspect --sitemap --format json
scripts/gsc.sh analytics query --days 30 --dimension page --limit 100 --format json
```
