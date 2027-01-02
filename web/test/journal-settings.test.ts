import { expect, test } from 'bun:test';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

test('a configured native inbox syncs once, never on a read, and keeps the original vault for links', () => {
	const root = mkdtempSync(join(tmpdir(), 'sjel-settings-'));
	try {
		const vault = join(root, 'Garden');
		const inbox = join(vault, 'Journal');
		const folder = join(root, 'Home', 'Journal');
		const setting = join(root, 'settings');
		mkdirSync(join(vault, '.obsidian'), { recursive: true });
		mkdirSync(join(inbox, 'Monthly'), { recursive: true });
		mkdirSync(folder, { recursive: true });
		writeFileSync(join(folder, 'Index.md'), 'Start');
		writeFileSync(join(inbox, 'Monthly', '2031-02.md'), '# February\n\n## Log\n- 2031-02-01 09:00 Robin\n');
		writeFileSync(setting, folder + '\n' + inbox + '\n');
		function run(...args: string[]) {
			const result = Bun.spawnSync([process.execPath, join(import.meta.dir, '../journal.ts'), setting, ...args]);
			expect(result.exitCode).toBe(0);
			return JSON.parse(result.stdout.toString());
		}
		expect(run()).toMatchObject({ vault: '', linkVault: 'Garden', notes: [{ id: 'Index' }] });
		expect(existsSync(setting + '.native.json')).toBe(false);
		expect(run('--sync').notes).toHaveLength(2);
		run('--sync');
		expect(readFileSync(join(folder, 'Monthly', '2031-02.md'), 'utf8').match(/Robin/g)).toHaveLength(1);
	} finally {
		rmSync(root, { recursive: true });
	}
});
