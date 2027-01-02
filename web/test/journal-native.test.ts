import { afterEach, beforeEach, expect, test } from 'bun:test';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { importNative } from '../journal-native.js';

let root: string, folder: string, inbox: string, state: string;
const month = 'Monthly/2031-02.md';
const line = '- 2031-02-02 04:05 Capture\n';
const capture = '# Month\n\n## Log\n' + line;
const mood = 'Mood/2031-02.md';
const check = '# Mood Log 2031-02\n\n## Check-ins\n\n- **2031-02-02 04:05** · `Good` <!-- id:abc -->';
const digest = 'Reflections/Weekly Digest.md';
const week = '# Weekly Digest\n\n## Week ending 2031-02-02\n\n- **Check-ins:** 1 (avg mood: 4.0 / 5)';
const trip = 'Reflections/Fixture — Trip Journal.md';
const photos = '# Fixture\n\n## Photos\n\n<!-- smiverk:trip-photos:start -->\n![[Assets/1.jpg]]\n<!-- smiverk:trip-photos:end -->';
const put = (path: string, value: string) => {
	mkdirSync(dirname(path), { recursive: true });
	writeFileSync(path, value);
};
const read = (path: string) => readFileSync(path, 'utf8');
const run = () => importNative(folder, inbox, state);

beforeEach(() => {
	root = mkdtempSync(join(tmpdir(), 'sjel-native-'));
	folder = join(root, 'private');
	inbox = join(root, 'vault', 'Journal');
	state = join(root, 'state.json');
	mkdirSync(folder);
	mkdirSync(inbox, { recursive: true });
});
afterEach(() => rmSync(root, { recursive: true }));

test('import only native files, once, and keep repeated lines in order', () => {
	const old = '# February\n\n## Log\n\n- 2031-02-01 Earlier\n\n## Next\n\nStay\n';
	put(join(folder, month), old);
	put(join(inbox, month), capture + line + '\n## Later\nIgnored\n');
	put(join(inbox, 'Reflections/Other.md'), 'Do not import');
	run();
	run();
	expect(read(join(folder, month))).toBe(old.replace('Earlier\n', 'Earlier\n' + line + line));
	expect(existsSync(join(folder, 'Reflections/Other.md'))).toBe(false);
	expect(read(state)).not.toContain('Capture');
});

test('a later capture does not restore an entry edited or deleted on the web', () => {
	put(join(inbox, month), capture + line);
	run();
	const changed = capture.replace('Capture', 'Correction');
	put(join(folder, month), changed);
	put(join(inbox, month), capture + line + line);
	run();
	expect(read(join(folder, month))).toBe(changed.replace('## Log\n', '## Log\n\n') + line);
	put(join(inbox, month), capture);
	expect(run).toThrow('Could not import');
	put(join(inbox, month), capture.replace('Capture', 'Updated') + line + line);
	expect(run).toThrow('Could not import');
});

for (const stage of ['before', 'after', 'concurrent']) {
	test('retry a stopped write: ' + stage, () => {
		put(join(inbox, month), capture);
		run();
		const log = JSON.parse(read(state));
		const key = Object.keys(log.files)[0]!;
		const after = new Bun.CryptoHasher('sha256').update(capture).digest('hex');
		put(state, JSON.stringify({ version: 1, files: {}, pending: { key, before: null, after, next: log.files[key] } }));
		if (stage === 'before') rmSync(join(folder, month));
		if (stage === 'concurrent') {
			put(join(folder, month), 'Changed');
			expect(run).toThrow('Could not import');
			expect(read(join(folder, month))).toBe('Changed');
			return;
		}
		run();
		expect(read(join(folder, month))).toBe(capture);
		expect(JSON.parse(read(state))).toEqual(log);
	});
}

for (const [file, initial, changed] of [
	[mood, check, check.replace('Good', 'Great')],
	[digest, week, week + '\n\n' + week.slice(17)],
	[trip, photos, photos.replace('1.jpg', '2.jpg')]
] as const) {
	test('mirror native edits and protect web edits for ' + file, () => {
		put(join(inbox, file), initial);
		run();
		expect(read(join(folder, file))).toBe(initial);
		put(join(inbox, file), changed);
		run();
		expect(read(join(folder, file))).toBe(changed);
		put(join(folder, file), 'Web edit');
		run();
		put(join(inbox, file), initial);
		expect(run).toThrow('Could not import');
		expect(read(join(folder, file))).toBe('Web edit');
		expect(read(join(inbox, file))).toBe(initial);
	});
}

test('do not replace an existing reflection on first import', () => {
	put(join(inbox, digest), week);
	put(join(folder, digest), 'Earlier weeks');
	expect(run).toThrow('Could not import');
	expect(read(join(folder, digest))).toBe('Earlier weeks');
});

test('invalid lines, dates and times leave the private note alone', () => {
	for (const bad of ['2031-02-29 12:00', '2031-03-01 10:00', '2031-02-03 25:00', 'bad']) {
		put(join(inbox, month), capture + '- ' + bad + ' Secret');
		expect(run).toThrow(/^Could not import native journal changes\. Check both journals and the import state before retrying\.$/);
		expect(existsSync(join(folder, month))).toBe(false);
	}
});

for (const target of ['source', 'folder', 'file', 'state', 'directory']) {
	test('refuse symbolic links at ' + target, () => {
		const other = join(root, 'other');
		put(join(other, month), capture);
		const path = { source: join(inbox, month), folder: join(folder, 'Monthly'), file: join(folder, month), state, directory: join(inbox, 'Monthly') }[target]!;
		if (!path.startsWith(inbox)) put(join(inbox, month), capture);
		mkdirSync(dirname(path), { recursive: true });
		symlinkSync(path.endsWith('Monthly') ? join(other, 'Monthly') : join(other, month), path);
		expect(run).toThrow('Could not import');
		expect(read(join(other, month))).toBe(capture);
	});
}

test('invalid check-ins, incomplete digests and broken galleries never replace a good note', () => {
	for (const [file, initial, invalid] of [
		[mood, check, check + '\n' + check.split('\n').at(-1)],
		[digest, week, week + '\n## Week ending 2031-02-31'],
		[trip, photos, photos.replace(':end', ':start')]
	] as const) {
		put(join(inbox, file), initial);
		run();
		put(join(inbox, file), invalid);
		expect(run).toThrow('Could not import');
		expect(read(join(folder, file))).toBe(initial);
		put(join(inbox, file), initial);
	}
});

test('reject nested roots, a state file in either journal and a damaged manifest', () => {
	put(join(inbox, month), capture);
	for (const location of [inbox, folder]) {
		expect(() => importNative(folder, inbox, join(location, 'state.json'))).toThrow('Could not import');
	}
	expect(() => importNative(root, inbox, state)).toThrow('Could not import');
	put(state, '{}');
	expect(run).toThrow('Could not import');
	expect(existsSync(join(folder, month))).toBe(false);
});
