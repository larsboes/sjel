/**
 * Runs the app with invented records, and shows each saved change in the browser at once:
 *
 *   bun run demo [port]
 *
 * `SJEL_DEMO_LARGE=1300` adds that many invented packages and 550 records of life to the graph.
 * `SJEL_DEMO_PLAN=1` shows Investments with a complete investment policy.
 * `SJEL_MAPS_DIR=<folder>` gives the map page its base maps. Without them it draws outlines.
 * The records are in a temporary folder that goes away at the end, so nothing real is read or changed.
 */
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const folder = mkdtempSync(join(tmpdir(), 'sjel-demo-'));
process.on('exit', () => rmSync(folder, { recursive: true, force: true }));
const data = join(folder, 'data');
const web = join(import.meta.dir, '..');
const port = process.argv[2] ?? '5180';
const login = 'me@example.com';
const filled = Bun.spawnSync([process.execPath, 'test/demo.ts', data], { cwd: web, stdout: 'ignore', stderr: 'inherit' });
if (filled.exitCode) process.exit(filled.exitCode);
const app = Bun.spawn([process.execPath, '--bun', 'vite', 'dev', '--port', port], {
	cwd: web,
	// No setting of this shell reaches the app, so it cannot find real data.
	env: { PATH: process.env.PATH, HOME: folder, SJEL_DATA_DIR: data, SJEL_DEV_LOGIN: login, SJEL_ADMINS: login, SJEL_MAPS_DIR: process.env.SJEL_MAPS_DIR },
	stdio: ['inherit', 'inherit', 'inherit']
});
for (const signal of ['SIGINT', 'SIGTERM'] as const) process.on(signal, () => app.kill(signal));
process.exit(await app.exited);
