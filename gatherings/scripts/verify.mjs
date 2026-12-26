// Verify a source snapshot without reading local deck data or replacing existing builds.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, lstatSync, readdirSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
execFileSync('node', ['--test', 'scripts/git-ignore.test.mjs'], { cwd: root, stdio: 'inherit' });
const files = execFileSync('git', ['ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', '.'], {
	cwd: root, encoding: 'utf8'
}).split('\0').filter(Boolean);
const scratch = mkdtempSync(join(tmpdir(), 'gatherings-verify-'));

try {
	for (const file of new Set(files)) {
		if (file.split('/').some((part) => /^(\.env|\.dev\.vars)(\.|$)/.test(part))) continue;
		if (/^apps\/karaoke\/(decks\/|\.media\/|\.deck-build\/|src\/lib\/generated\/)/.test(file)) continue;
		const source = join(root, file);
		if (!lstatSync(source, { throwIfNoEntry: false })?.isFile()) continue;
		mkdirSync(dirname(join(scratch, file)), { recursive: true });
		copyFileSync(source, join(scratch, file));
	}
	const env = { ...process.env };
	delete env.KARAOKE_DECKS_DIR;
	for (const [catalog, message] of [
		[undefined, /Deploy requires KARAOKE_DECKS_DIR/],
		[join(scratch, 'apps/karaoke/fixtures'), /production catalog must be outside/]
	]) {
		const productionEnv = catalog ? { ...env, KARAOKE_DECKS_DIR: catalog } : env;
		assert.throws(() => execFileSync('node', ['apps/karaoke/scripts/build-decks.mjs', '--production'], {
			cwd: scratch, env: productionEnv, stdio: 'pipe'
		}), (error) => message.test(error.stderr?.toString() ?? ''));
	}
	for (const args of [
		['ci', '--ignore-scripts', '--no-audit', '--no-fund'],
		['run', 'decks'],
		['run', 'check'],
		['test'],
		['run', 'build']
	]) execFileSync('npm', args, { cwd: scratch, env, stdio: 'inherit' });

	const karaoke = join(scratch, 'apps/karaoke');
	const manifest = JSON.parse(readFileSync(join(karaoke, 'src/lib/generated/decks.json'), 'utf8'));
	const expected = ['sample-listed', 'sample-unlisted'];
	assert.deepEqual(manifest.catalog.map(({ slug }) => slug), expected);
	assert.deepEqual(readdirSync(join(karaoke, '.svelte-kit/cloudflare/client/media/decks')).sort(), expected);
} finally {
	rmSync(scratch, { recursive: true, force: true });
}
