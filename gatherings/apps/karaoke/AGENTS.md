# Karaoke agent bootstrap

Password-protected deck library. Read the [workspace README](../../README.md) for
installation, private data paths and deployment.

- `fixtures/` has the small synthetic catalog and slide source for local checks.
- `KARAOKE_DECKS_DIR` selects the external library: `catalog.json` plus the listed and
  unlisted slides. Keep deck sources and authoring assets outside Sjel.
- `npm run decks` renders slide sources to PDF and WebP under `.media/`, and writes the
  ignored `src/lib/generated/decks.json`. Use `npm run decks:force` to rebuild everything.
- `private` entries are never rendered or included in the manifest. `unlisted` entries
  stay off the index but can be opened by link behind the same login as listed decks.
- **Never put private files in `static/`.** The adapter serves that directory before app
  hooks. `scripts/copy-media.mjs` copies `.media/` into the Worker asset directory after
  Vite builds; `/media/*` routes to the Worker first. The checked `/s/` route reads the
  binding after session validation.
- Keep `KARAOKE_KEY` in Cloudflare or ignored app-local dev bindings. Never log or commit
  it. Rotation logs out existing sessions.
- Use `npm run verify` from the Gatherings root with synthetic fixtures. Deploy only with
  the app script, which refuses to ship the in-repo fixture or an incomplete private catalog.
