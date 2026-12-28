# Web search — local SearXNG instance (optional integration)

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
