import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { test } from 'node:test';

const root = new URL('../', import.meta.url);

for (const app of ['karaoke']) {
	test(`${app} ignores local configuration but allows templates`, () => {
		const path = (name) => `apps/${app}/${name}`;
		const local = ['.env', '.env.test', '.env.local', '.dev.vars', '.dev.vars.local'].map(path);
		const templates = ['.env.example', 'dev.vars.example'].map(path);
		if (app === 'karaoke') {
			local.push(...['decks/catalog.json', '.media/decks/sample.pdf', 'src/lib/generated/decks.json'].map(path));
			templates.push(path('fixtures/catalog.json'));
		}
		const ignored = execFileSync('git', ['check-ignore', '--no-index', '-z', '--stdin'], {
			cwd: root,
			encoding: 'utf8',
			input: [...local, ...templates, ''].join('\0')
		}).split('\0').filter(Boolean);
		assert.deepEqual(ignored, local);
	});
}
