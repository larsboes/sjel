# Gatherings

A personal Cloudflare Worker, the Karaoke deck library, with its shared packages. The invitation app Hearth moved to
[cloudflare-workers](https://github.com/larsboes/cloudflare-workers) on 2026-12-24.
This is the source migration of an earlier private app. It does not move
Cloudflare resources, private content, or deployment credentials.

| App | What it does | Worker |
|---|---|---|
| [Karaoke](apps/karaoke/AGENTS.md) | Password-protected slide deck library and player | `karaoke` |
| [Shared packages](packages/) | UI and Web Crypto session helpers | — |

## Develop and verify

From `sjel/gatherings`:

```sh
npm ci
npm run dev:karaoke             # synthetic decks unless KARAOKE_DECKS_DIR is set
npm run verify                  # clean snapshot: check, test and build; no deploy
```

Karaoke deck conversion requires LibreOffice, Poppler and WebP tools
(`brew install --cask libreoffice`; `brew install poppler webp`). To run checks or tests
directly on a fresh checkout, run `npm run decks` first to create the deck manifest.
Use the app's `dev.vars.example` as a template for local-only bindings.

The isolated verifier uses only synthetic deck data. For a browser smoke test,
build locally with no private deck path and launch `npm run preview -w @workers/karaoke` with test-only local bindings. Set `GATHERINGS_PLAYWRIGHT_MODULE` to an installed Playwright entry point if
needed, then run `node scripts/test-browser.mjs` from here. It checks the
Karaoke login screen at three widths, and theme switching and persistence in both device
schemes at phone width.

The shared UI package owns theme preference and the nonce-based first-paint script.

## Private state and deployment

- Worker secrets stay in Cloudflare. Local Wrangler state and
  app binding files are ignored. Never put private content in `static/`, which can bypass app hooks.
- The Karaoke catalog, source slides and their authoring assets live in the vault, in
  `Areas/Digital/Karaoke Decks/`. The vault snapshots back them up. Local fixture checks
  do not need them. A release of the real library does. Set `KARAOKE_DECKS_DIR` to the
  absolute path, for example
  `"$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault/Areas/Digital/Karaoke Decks"`.
  Generated manifests and slide media are ignored.
- Keep deploys manual and per app. Commit source and migration changes and verify the clean
  build first. With
  `KARAOKE_DECKS_DIR` set to the complete library, `npm run deploy:karaoke` converts the slides
  before deploying. It refuses the in-repo fixture and a missing or incomplete private catalog.
  Do not call Wrangler deploy directly or change the Git integration as part of a local build.
