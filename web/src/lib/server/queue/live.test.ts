import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { job, live, node, older, scenario } from '../../../../test/queue.js';
import { readQueue } from './live.js';

const now = 1_800_000_000;
let folder: string;
beforeEach(() => (folder = mkdtempSync(join(tmpdir(), 'queue-'))));
afterEach(() => rmSync(folder, { recursive: true }));

function read(data: unknown, file = 'live.json') {
	writeFileSync(join(folder, file), typeof data === 'string' ? data : JSON.stringify(data));
	return readQueue(folder, () => now);
}
const one = (more: object) => live(now, [node(now, 'node-b')], [{ ...job(now, 1, 'own/example', 'check', 'queued'), ...more }]);

test('a live file gives its machines and jobs, and only the fields that the app knows', async () => {
	const report = await read({ ...scenario('busy', now), log: '/private' });
	expect(report?.queue?.nodes.map(({ name }) => name)).toEqual(['node-a', 'node-b']);
	expect(report?.queue?.jobs).toHaveLength(9);
	expect(report?.queue?.jobs[0]).toMatchObject({ state: 'running', estimate: { node: 'node-b' }, actions: ['cancel'] });
	expect(JSON.stringify(report)).not.toContain('private');
	for (const name of ['calm', 'no-estimates', 'pc-off', 'too-warm', 'reserved', 'failed', 'retried', 'repaired'])
		expect([name, (await read(scenario(name, now)))?.queue === null]).toEqual([name, false]);
});

test('after 30 seconds only the time of the last contact is left', async () => {
	const at = async (updatedAt: number) => read({ ...scenario('calm', now), updatedAt });
	expect((await at(now - 30))?.queue?.expiresAt).toBe(now);
	expect(await at(now - 30.1)).toEqual({ checkedAt: now, updatedAt: now - 30.1, queue: null });
	expect(await at(now + 0.1)).toBeNull();
});

test('an old sample makes only its own machine unknown', async () => {
	const samples = [now - 119, now - 121, null, now + 5, now + 500];
	const nodes = samples.map((sampledAt, index) => node(now, `node-${index}`, { sampledAt }));
	const report = await read(live(now, nodes, []));
	expect(report?.queue?.nodes.map(({ freshUntil }) => freshUntil >= now)).toEqual([true, false, false, true, false]);
	expect(report?.queue?.nodes[3]?.sampledAt).toBe(now);
});

test('an unknown state or action does not break the page, and has no buttons', async () => {
	const [odd] = (await read(one({ state: 'paused', actions: ['cancel'] })))!.queue!.jobs;
	expect(odd).toMatchObject({ state: 'paused', actions: [] });
	const [known] = (await read(one({ actions: ['cancel', 'explode'] })))!.queue!.jobs;
	expect(known!.actions).toEqual(['cancel']);
});

test('a file with a wrong version, shape or size is unavailable, also beside a good older file', async () => {
	writeFileSync(join(folder, 'queue.json'), JSON.stringify(older(now)));
	const good = scenario('busy', now);
	for (const bad of ['{', { ...good, version: 2 }, { ...good, updatedAt: 'now' }, { ...good, limits: null }, { ...good, more: 'x'.repeat(300 * 1024) }])
		expect(await read(bad)).toBeNull();
	expect(await read({ ...good, jobs: [good.jobs[0], good.jobs[0]] })).toBeNull();
	expect(await read({ ...good, nodes: [good.nodes[0], good.nodes[0]] })).toBeNull();
	expect(await read({ ...good, jobs: Array.from({ length: 257 }, (_, index) => job(now, index, 'a', 'b', 'passed')) })).toBeNull();
	for (const bad of [
		{ id: 'a'.repeat(31) }, { project: '/private/example' }, { kind: '../test' }, { reason: 'See /var/log/example' },
		{ node: 'line\ntwo' }, { submittedAt: now + 1 }, { endedAt: -1 }, { position: 1.5 },
		{ waiting: [{ node: 'node-b', reason: 'a/b' }] }, { estimate: { node: 'node-b', startAt: now + 9, endAt: now } }
	])
		expect([bad, await read(one(bad))]).toEqual([bad, null]);
});

test('only a missing live file means the older one, which has no machines and no actions', async () => {
	expect(await readQueue(folder)).toBeNull();
	const report = await read(older(now), 'queue.json');
	expect(report?.queue).toMatchObject({ limits: null, nodes: [] });
	expect(report?.queue?.jobs.map(({ state, node, actions, estimate }) => [state, node, actions, estimate])).toEqual([
		['running', 'node-b', [], null],
		['queued', null, [], null],
		['passed', 'node-a', [], null]
	]);
	expect((await read({ ...older(now), updatedAt: now - 40 }, 'queue.json'))?.queue).toBeNull();
});
