#!/usr/bin/env node
/**
 * Copies the built deck media into the Worker's asset directory.
 *
 * It has to happen after `vite build`, and the files have to stay out of `static/`, because the
 * adapter serves everything under `static/` before any hook runs: a password could not gate it.
 * From here the assets are reachable at `/media/…`, which `wrangler.jsonc` hands to the Worker
 * first, and the `/s/…` route is the only thing that reads them.
 */

import { cp, rm, stat, readdir } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const APP = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const from = join(APP, '.media/decks');
const to = join(APP, '.svelte-kit/cloudflare/client/media/decks');

await stat(from).catch(() => {
	console.error(`✗ ${from} is missing. Run \`npm run decks\` first.`);
	process.exit(1);
});

await rm(to, { recursive: true, force: true });
await cp(from, to, { recursive: true });
const files = await readdir(to, { recursive: true });
console.log(`media: ${files.length} files to ${to.replace(`${APP}/`, '')}`);
