# Gatherings agent bootstrap

The Karaoke Worker and its shared packages. Read the app's own `AGENTS.md` before touching it:

| Path | Read |
|---|---|
| `apps/karaoke` | `apps/karaoke/AGENTS.md` — deck library, conversion pipeline, password gate |
| `packages/security` | Signed-session and token helpers, used by the app |
| `packages/ui` | `src/tokens.css`, the design tokens |

## Rules that belong to the monorepo

- A change in `packages/` needs the checks of the app too.
- `npm run deploy:karaoke` is the only deploy. Never call `wrangler deploy` directly.
- Each app has its own Worker name, secrets and `.dev.vars`. A secret belongs to exactly one app.
- Root scripts fan out with `--workspaces`; a failing workspace stops the run. That is intended.
- Stage only your own files (`git add <paths>`). Other agent sessions may edit this checkout.

## Where the plan lives

In `docs/Gatherings/` (private notes). Hearth's plan moved with its code to [cloudflare-workers](https://github.com/larsboes/cloudflare-workers).
