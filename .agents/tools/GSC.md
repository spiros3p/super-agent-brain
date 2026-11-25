# Google Search Console (optional integration)

Use `scripts/gsc.sh`. Pinned CLI: `@gsc-cli/cli@0.0.4`.

## Access

- Auth: service-account JSON at `~/.config/opencode/gsc/service-account.json` (`chmod 600`) if present; otherwise uses gcloud ADC (`~/.config/gcloud/application_default_credentials.json`) or `GOOGLE_APPLICATION_CREDENTIALS`.
- Never commit, print, or log credentials.

## Install

```sh
npm install --prefix "$HOME/.config/opencode" @gsc-cli/cli@0.0.4
```

## Commands

```sh
scripts/gsc.sh doctor --format json
scripts/gsc.sh sites list --format json
scripts/gsc.sh config set defaultSite sc-domain:example.com
scripts/gsc.sh sitemaps submit https://example.com/sitemap.xml --format json
scripts/gsc.sh inspect --sitemap --format json
scripts/gsc.sh analytics query --days 30 --dimension page --limit 100 --format json
```
