import { expect, test } from 'bun:test';
import { job as liveJob, node as liveNode, scenario } from '../../../test/queue.js';
import { matchesExample } from '../../../test/phone/example.js';
import type { Job, Node, Queue } from './model.js';
import { ago, counts, duration, group, headline, jobsOn, machine, needsOwner, rowText, timeline } from './view.js';

const now = 1_800_000_000;
const job = (index: number, state: string, more: object = {}) => liveJob(now, index, 'own/app', 'check', state, more) as Job;
const node = (more: object = {}) => ({ ...liveNode(now, 'node-b'), freshUntil: now + 100, ...more }) as Node;
const queue = (name: string): Queue => {
	const { limits, nodes, jobs } = scenario(name, now);
	return { expiresAt: now + 30, limits, nodes: nodes.map((one) => ({ ...one, freshUntil: now + 100 })), jobs: jobs as Job[] };
};
const groups = (name: string) => group(queue(name).jobs, now);
const ids = (jobs: Job[]) => jobs.map(({ id }) => Number.parseInt(id, 16));

test('machine focus follows estimates and blockers but keeps failures from every machine', () => {
	const all = groups('busy');
	all.failed.push(job(11, 'failed', { node: 'node-b' }));
	const a = jobsOn(all, 'node-a');
	expect(ids(a.failed)).toEqual([11]);
	expect(ids(a.running)).toEqual([3]);
	expect(ids(a.waiting)).toEqual([6]);
	expect(rowText(a.waiting[0]!, now, 'node-b').main).toContain('node-b');
	expect(ids(a.finished)).toEqual([]);
	expect(ids(jobsOn(all, 'node-b').waiting)).toEqual([4, 5, 6, 7]);
	expect(jobsOn(all, '')).toBe(all);
});

test('failed, timed out and interrupted jobs come first, the newest on top', () => {
	const ended = (index: number, state: string, minutes: number) => job(index, state, { endedAt: now - minutes * 60 });
	const all = group([ended(1, 'failed', 30), ended(2, 'timeout', 10), ended(3, 'interrupted', 20), ended(4, 'cancelled', 5), ended(5, 'expired', 6)], now);
	expect([ids(all.failed), ids(all.finished)]).toEqual([[2, 3, 1], [4, 5]]);
});

test('a failure leaves the top when something newer of the same project and kind passes', () => {
	const failed = job(1, 'failed', { submittedAt: now - 600, endedAt: now - 300 });
	const passed = (more: object) => job(2, 'passed', { submittedAt: now - 200, endedAt: now - 100, ...more });
	const top = (...jobs: Job[]) => ids(group(jobs, now).failed);
	expect(top(failed, passed({}))).toEqual([]);
	expect(top(failed, passed({ kind: 'build' }))).toEqual([1]);
	expect(top(failed, passed({ project: 'own/other' }))).toEqual([1]);
	// It ran later, but its input is older than the one that failed.
	expect(top(failed, passed({ submittedAt: now - 900 }))).toEqual([1]);
	expect(top(failed, job(3, 'running', { submittedAt: now - 10 }))).toEqual([1]);
	const ended = (hours: number) => job(1, 'failed', { submittedAt: now - 30 * 3600, endedAt: now - hours * 3600 });
	expect([top(ended(24)), top(ended(24.1))]).toEqual([[1], []]);
	expect(top(job(1, 'failed', { submittedAt: null }))).toEqual([1]);
});

test('a failed job needs the owner for a day, or until something newer of the same project and kind passes', () => {
	const hour = 3600;
	const failed = job(1, 'failed', { submittedAt: now - 2 * hour, endedAt: now - hour });
	const passed = (more: object) => job(2, 'passed', { submittedAt: now - 600, endedAt: now - 100, ...more });
	const needs = (...jobs: Job[]) => ids(needsOwner(jobs, now));
	expect(needs(failed)).toEqual([1]);
	expect(needs(failed, passed({}))).toEqual([]);
	expect([needs(failed, passed({ kind: 'build' })), needs(failed, passed({ project: 'own/other' }))]).toEqual([[1], [1]]);
	// It passed later, but its input is older than the one that failed.
	expect(needs(failed, passed({ submittedAt: now - 3 * hour }))).toEqual([1]);
	expect(needs(failed, job(3, 'running', { submittedAt: now - 10 }))).toEqual([1]);
	const ended = (hours: number) => ({ ...failed, submittedAt: now - 30 * hour, endedAt: now - hours * hour });
	expect([needs(ended(24)), needs(ended(24.1))]).toEqual([[1], []]);
	// The older file has no end of a job.
	expect(needs({ ...failed, endedAt: null })).toEqual([1]);
	expect(needs({ ...failed, endedAt: null, submittedAt: now - 25 * hour })).toEqual([]);
	expect(needs({ ...failed, endedAt: null, submittedAt: null })).toEqual([]);
	const states = ['timeout', 'interrupted', 'cancelled', 'expired', 'passed', 'queued', 'running'];
	expect(needs(...states.map((state, i) => job(i + 1, state, { kind: state, endedAt: now - (10 - i) })))).toEqual([2, 1]);
});

test('a retry stands beside its old job until it passes', () => {
	expect([groups('retried').failed.length, groups('retried').running.length]).toEqual([1, 1]);
	expect(groups('repaired').failed).toEqual([]);
});

test('waiting jobs keep their order, and an unknown state is never lost', () => {
	const all = group([job(1, 'queued', { position: 2 }), job(2, 'queued', { position: 1 }), job(3, 'paused'), job(4, 'lost', { endedAt: now })], now);
	expect([ids(all.waiting), ids(all.running), ids(all.finished)]).toEqual([[2, 1], [3], [4]]);
	expect(rowText(job(3, 'paused'), now).main).toBe('paused');
});

test('a row tells the time left or why the job waits', () => {
	const estimate = { node: 'node-b', startAt: now + 360, endAt: now + 600 };
	const waiting = [{ node: 'node-a', reason: 'thermal' }, { node: 'node-b', reason: 'busy' }];
	expect(rowText(job(1, 'queued', { waiting }), now)).toEqual({ main: 'node-a is too warm', more: '' });
	expect(rowText(job(1, 'queued', { waiting, estimate }), now)).toEqual({ main: 'node-b is busy', more: 'starts in about 6 min' });
	expect(rowText(job(1, 'queued', { waiting: [{ node: 'node-b', reason: 'needs update' }] }), now).main).toBe('node-b: needs update');
	expect(rowText(job(1, 'running', { estimate, node: 'node-b' }), now)).toEqual({ main: 'about 10 min left', more: 'on node-b' });
	expect(rowText(job(1, 'running', { startedAt: now - 720 }), now).main).toBe('for 12 min');
	expect(rowText(job(1, 'running', { startedAt: now - 720, estimate: { ...estimate, endAt: now - 1 } }), now).main).toBe('for 12 min');
	expect(rowText(job(1, 'timeout', { endedAt: now - 720 }), now).main).toBe('Timed out 12 min ago');
});

test('the first sentence', () => {
	expect(headline(groups('calm'), now)).toBe('Nothing runs or waits.');
	expect(headline(groups('busy'), now)).toBe('3 jobs run and 4 wait. The next one starts in about 6 min.');
	expect(headline(groups('pc-off'), now)).toBe('2 jobs wait. First in line: node-b does not answer.');
	expect(headline(groups('no-estimates'), now)).toBe('2 jobs run and 2 wait. First in line: node-b is busy.');
	expect(headline(groups('retried'), now)).toBe('1 job failed. 1 job runs.');
	expect(headline(groups('reserved'), now)).toBe('1 job waits.');
	expect(counts(groups('busy'))).toBe('3 running, 4 waiting');
});

test('a machine shows only what is known', () => {
	const limits = { holdC: 75, stopC: 78 };
	const of = (more: object) => machine(node(more), limits, now);
	expect(of({ load: 3.1 }).figures).toEqual({ load: '26%', temperature: 48, heat: 'normal', freeGb: '11.5' });
	expect(of({ load: 3.14, threads: null, temperatureC: null }).figures).toMatchObject({ load: '3.1', temperature: null });
	expect([74.9, 75, 78].map((temperatureC) => of({ temperatureC }).figures?.heat)).toEqual(['normal', 'hold', 'stop']);
	expect(of({ state: 'off' })).toMatchObject({ stateText: 'No answer', figures: null });
	expect(of({ sampledAt: now - 130, freshUntil: now - 10 })).toMatchObject({ state: 'unknown', figures: null, notes: ['Last figures from 2 min ago'] });
	expect(of({ sampledAt: now - 44 }).notes).toEqual(['Figures from 44 s ago']);
	expect(of({ blocked: 'thermal', game: true })).toMatchObject({ blocked: 'too warm', notes: ['A game runs'] });
	expect(of({ blocked: 'game', game: true })).toMatchObject({ blocked: 'a game runs', notes: [] });
	expect(of({ blocked: 'reserved for minecraft' }).blocked).toBe('reserved for minecraft');
});

test('the timeline draws only what has an estimate, and a running job without one has no end', () => {
	const busy = timeline(queue('busy'), groups('busy'), now);
	expect(busy.marks.map(({ label }) => label)).toEqual(['Now', '+10 min', '+20 min']);
	expect(busy.lanes.get('node-b')!.bars.map(({ waiting, left, width }) => [waiting, Math.round(left), Math.round(width!)])).toEqual([
		[false, 0, 60],
		[false, 0, 20],
		[true, 20, 13],
		[true, 60, 37]
	]);
	const none = timeline(queue('no-estimates'), groups('no-estimates'), now);
	expect(none.marks).toEqual([]);
	expect(none.lanes.get('node-b')!.bars).toMatchObject([{ waiting: false, width: null }]);
});

test('durations', () => {
	expect([20, 90, 3600, 4800, 200_000].map(duration)).toEqual(['less than 1 min', '2 min', '1 h', '1 h 20 min', '2 days']);
	expect([-3, 3.9, 60].map(ago)).toEqual(['0 s ago', '3 s ago', '1 min ago']);
});

test('the cases that the native queue must show the same', async () => {
	const old = (index: number, hours: number, more: object = {}) =>
		job(index, 'failed', { kind: `kind-${index}`, submittedAt: now - (hours + 1) * 3600, endedAt: now - hours * 3600, ...more });
	const edges: Queue = {
		expiresAt: now + 30, limits: null, nodes: [],
		jobs: [
			old(1, 23), old(2, 25), old(3, 25, { endedAt: null }), old(4, 1, { endedAt: null, submittedAt: null }), old(5, 2, { state: 'timeout' }),
			job(6, 'paused'), job(7, 'lost', { endedAt: now - 90 }), job(8, 'cancelling', { node: 'node-b' }),
			job(9, 'queued', { reason: 'Waiting for node-b' }), job(10, 'queued', { position: 1, waiting: [{ node: 'node-b', reason: 'needs update' }] }),
			job(11, 'running', { startedAt: now - 5, node: 'node-b', estimate: { node: 'node-b', startAt: now - 5, endAt: now + 55 }, actions: ['cancel', 'move-up'] }),
			job(12, 'running'), job(13, 'interrupted', { endedAt: now - 200_000 })
		]
	};
	const cases = [...['calm', 'busy', 'no-estimates', 'pc-off', 'too-warm', 'failed', 'retried', 'repaired'].map((name) => [name, queue(name)] as const), ['edges', edges] as const];
	const list = (jobs: Job[]) => jobs.map(({ id }) => id);
	await matchesExample('queue-cases', cases.map(([name, queue]) => {
		const { failed, running, waiting, finished } = group(queue.jobs, now);
		return {
			name,
			answer: { checkedAt: now, updatedAt: now, queue },
			failed: list(failed), running: list(running), waiting: list(waiting), finished: list(finished),
			needs_owner: list(needsOwner(queue.jobs, now)),
			texts: Object.fromEntries(queue.jobs.map((one) => [one.id, rowText(one, now)]))
		};
	}));
});
