import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { readDispatch } from './dispatch.js';

const now = 1_800_000_000;
const job = {
	id: 'a'.repeat(32),
	project: 'own/example',
	kind: 'test',
	state: 'queued',
	worker: null,
	reason: 'Waiting for a worker',
	needs: ['macOS', 'GPU'],
	input: '123456abcdef',
	submittedAt: now - 60
};
const snapshot = { version: 1, updatedAt: now, jobs: [job] };
const jobs = (states: string[], start = 0) =>
	states.map((state, index) => ({ ...job, state, id: (start + index).toString(16).padStart(32, '0') }));

let folder: string;
let file: string;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'dispatch-'));
	file = join(folder, 'queue.json');
});
afterEach(() => rmSync(folder, { recursive: true }));

function read(data: unknown) {
	writeFileSync(file, JSON.stringify(data));
	return readDispatch(file, () => now);
}

test('dispatch projects only known fields and reads each replacement', async () => {
	const running = { ...job, state: 'running', worker: 'worker-1', reason: '', needs: [], submittedAt: null };
	const first = await read({ ...snapshot, path: '/private', jobs: [{ ...job, log: 'private' }] });
	expect(first?.queue?.active).toEqual([job]);
	expect(JSON.stringify(first)).not.toContain('private');
	expect((await read({ ...snapshot, jobs: [running] }))?.queue?.active).toEqual([running]);
});

test('only a fresh, valid dispatch can be idle, including exactly 30 seconds', async () => {
	const empty = { ...snapshot, jobs: [], updatedAt: now - 30 };
	expect((await read(empty))?.queue).toEqual({ expiresAt: now, active: [], recent: [] });
	const stale = { ...snapshot, updatedAt: now - 30.1 };
	expect(await read(stale)).toEqual({ checkedAt: now, updatedAt: stale.updatedAt, queue: null });
	expect(await read({ ...empty, updatedAt: now + 0.1 })).toBeNull();
});

test('dispatch separates all active states from the six recent results', async () => {
	const active = jobs(['queued', 'running', 'cancelling', ...Array(55).fill('queued')]);
	const recent = jobs(
		['passed', 'failed', 'interrupted', 'expired', 'cancelled', 'timeout'],
		active.length
	);
	const current = await read({ ...snapshot, jobs: [...recent, ...active] });
	expect(current?.queue?.active).toEqual(active);
	expect(current?.queue?.recent).toEqual(recent);
	expect(await read({ ...snapshot, jobs: jobs(Array(65).fill('running')) })).toBeNull();
	expect(await read({ ...snapshot, jobs: jobs(Array(7).fill('passed')) })).toBeNull();
});

test('missing, corrupt and invalid dispatch files never produce an empty queue', async () => {
	expect(await readDispatch(file)).toBeNull();
	writeFileSync(file, '{');
	expect(await readDispatch(file)).toBeNull();
	expect(await read({ ...snapshot, extra: 'x'.repeat(1024 * 1024) })).toBeNull();
	for (const bad of [{ version: 2 }, { updatedAt: 'now' }, { jobs: {} }, { jobs: [job, job] }])
		expect(await read({ ...snapshot, ...bad })).toBeNull();
	for (const bad of [
		{ id: 'a'.repeat(31) }, { input: '123456ABCDEF' }, { state: 'unknown' },
		{ state: 'constructor' }, { submittedAt: now + 1 }, { submittedAt: -1 },
		{ needs: [1] }, { worker: false }, { project: '/private/example' }, { kind: '../test' },
		{ project: 'own/../secret' }, { reason: 'See logs/private.txt' },
		{ reason: 'See /var/log/example' }, { needs: ['C:\\private'] }, { worker: 'line\ntwo' }
	])
		expect(await read({ ...snapshot, jobs: [{ ...job, ...bad }] })).toBeNull();
});
