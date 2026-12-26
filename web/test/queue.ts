/**
 * Invented queues for the tests, and a stand-in for the job broker to try the page:
 *
 *   bun test/queue.ts /tmp/sjel-queue busy
 *   SJEL_QUEUE_DIR=/tmp/sjel-queue SJEL_QUEUE_CONTROL=/tmp/sjel-queue/control.sock bun test/serve.ts /tmp/sjel-web-demo
 *
 * It keeps the file fresh and takes the actions. A line on its input, such as `failed`, changes the scenario.
 */
import { mkdirSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const MINUTE = 60;
const ID = (index: number) => index.toString(16).padStart(32, '0');

export type LiveJob = ReturnType<typeof job>;
export type LiveNode = ReturnType<typeof node>;

export const node = (now: number, name: string, more: object = {}) => ({
	name,
	platform: 'x86_64-linux',
	state: 'on',
	sampledAt: now - 5 as number | null,
	threads: 12,
	load: 1.1 as number | null,
	temperatureC: 48 as number | null,
	memoryMb: 15900,
	freeMemoryMb: 11800 as number | null,
	slots: 1,
	blocked: null as string | null,
	game: false,
	ci: false,
	...more
});

export const job = (now: number, index: number, project: string, kind: string, state: string, more: object = {}) => ({
	id: ID(index),
	project,
	kind,
	state,
	node: null as string | null,
	platforms: ['x86_64-linux'],
	needs: [] as string[],
	position: null as number | null,
	waiting: [] as { node: string; reason: string }[],
	submittedAt: now - 12 * MINUTE,
	startedAt: null as number | null,
	endedAt: null as number | null,
	estimate: null as { node: string; startAt: number; endAt: number } | null,
	reason: '',
	actions: [] as string[],
	...more
});

export const live = (now: number, nodes: LiveNode[], jobs: LiveJob[]) => ({
	version: 1,
	updatedAt: now,
	limits: { holdC: 75, stopC: 78 },
	nodes,
	jobs
});

/** One queue for each thing that the page must show. `now` is in Unix seconds. */
export function scenario(name: string, now: number): ReturnType<typeof live> {
	const estimate = (at: string, from: number, to: number) => ({ node: at, startAt: now + from * MINUTE, endAt: now + to * MINUTE });
	const mbp = (more: object = {}) => node(now, 'node-a', { threads: 8, load: 1.4, temperatureC: 55, freeMemoryMb: 9700, ...more });
	const pc = (more: object = {}) => node(now, 'node-b', more);
	const run = (index: number, project: string, kind: string, on: string, minutes: number, more: object = {}) =>
		job(now, index, project, kind, 'running', { node: on, startedAt: now - minutes * MINUTE, actions: ['cancel'], ...more });
	const wait = (index: number, position: number, project: string, kind: string, waiting: [string, string][], more: object = {}) =>
		job(now, index, project, kind, 'queued', {
			position,
			waiting: waiting.map(([at, reason]) => ({ node: at, reason })),
			actions: position > 1 ? ['move-up', 'cancel'] : ['cancel'],
			submittedAt: now - (10 - position) * MINUTE,
			...more
		});
	const end = (index: number, project: string, kind: string, state: string, minutes: number, more: object = {}) =>
		job(now, index, project, kind, state, {
			node: 'node-b',
			submittedAt: now - (minutes + 9) * MINUTE,
			startedAt: now - (minutes + 6) * MINUTE,
			endedAt: now - minutes * MINUTE,
			...more
		});
	const done = [end(90, 'sjel/docs', 'check', 'passed', 17), end(91, 'own/blog', 'build', 'cancelled', 48)];
	const failed = end(80, 'own/data-kit', 'export', 'failed', 12, { reason: 'Exit code 1', actions: ['retry'] });

	switch (name) {
		case 'calm':
			return live(now, [mbp(), pc()], done);
		case 'busy':
			return live(
				now,
				[mbp({ load: 5.1, temperatureC: 68, freeMemoryMb: 5300, game: true }), pc({ load: 10.9, temperatureC: 71, freeMemoryMb: 2700, slots: 2 })],
				[
					run(1, 'own/room-capture', 'train-model', 'node-b', 12, { estimate: estimate('node-b', -12, 18), needs: ['gpu'] }),
					run(2, 'own/data-kit', 'batch-embed', 'node-b', 8, { estimate: estimate('node-b', -8, 6) }),
					run(3, 'sjel/web', 'preview', 'node-a', 3, { estimate: estimate('node-a', -3, 3) }),
					wait(4, 1, 'sjel/rail', 'check', [['node-b', 'busy']], { estimate: estimate('node-b', 6, 10) }),
					wait(5, 2, 'own/audio-lab', 'transcribe', [['node-b', 'memory']], { estimate: estimate('node-b', 18, 29), needs: ['gpu'] }),
					wait(6, 3, 'own/client-site', 'playwright-suite', [['node-a', 'game'], ['node-b', 'busy']]),
					wait(7, 4, 'own/swift-tool', 'snapshot-render', [['node-b', 'busy']]),
					...done
				]
			);
		case 'no-estimates':
			return live(
				now,
				[mbp({ load: 3.9, temperatureC: 63 }), pc({ load: 8.2, temperatureC: 69, freeMemoryMb: 4100, sampledAt: now - 44 })],
				[
					run(1, 'own/room-capture', 'train-model', 'node-b', 74),
					run(2, 'sjel/web', 'check', 'node-a', 2),
					wait(3, 1, 'sjel/rail', 'check', [['node-b', 'busy']]),
					wait(4, 2, 'own/audio-lab', 'transcribe', [['node-b', 'busy']]),
					...done
				]
			);
		case 'pc-off':
			return live(
				now,
				[mbp(), pc({ state: 'off', sampledAt: now - 4000, load: null, temperatureC: null, freeMemoryMb: null })],
				[
					wait(1, 1, 'own/room-capture', 'train-model', [['node-b', 'off']], { needs: ['gpu'] }),
					wait(2, 2, 'own/audio-lab', 'transcribe', [['node-b', 'off']], { needs: ['gpu'] }),
					...done
				]
			);
		case 'too-warm':
			return live(
				now,
				[mbp({ temperatureC: 79, load: 7.8, blocked: 'thermal' }), pc({ temperatureC: 76, load: 11.6, blocked: 'thermal', freeMemoryMb: 6100 })],
				[
					run(1, 'own/room-capture', 'train-model', 'node-b', 22, { estimate: estimate('node-b', -22, 9) }),
					wait(2, 1, 'sjel/rail', 'check', [['node-b', 'thermal'], ['node-a', 'thermal']]),
					...done
				]
			);
		case 'reserved':
			return live(
				now,
				[mbp({ blocked: 'reserved for minecraft 2026-12-27 19:00 to 23:30', game: true }), pc()],
				[wait(1, 1, 'sjel/web', 'check', [['node-a', 'reserved for minecraft 2026-12-27 19:00 to 23:30']]), ...done]
			);
		case 'failed':
			return live(now, [mbp(), pc()], [failed, end(81, 'own/room-capture', 'eval', 'timeout', 34, { reason: 'Longer than 30 minutes', actions: ['retry'] }), ...done]);
		case 'retried':
			return live(now, [mbp(), pc()], [run(1, 'own/data-kit', 'export', 'node-b', 1, { submittedAt: now - 2 * MINUTE }), { ...failed, actions: [] }, ...done]);
		case 'repaired':
			return live(now, [mbp(), pc()], [{ ...failed, actions: [] }, end(1, 'own/data-kit', 'export', 'passed', 1, { submittedAt: now - 5 * MINUTE }), ...done]);
		case 'stale':
			return { ...scenario('busy', now), updatedAt: now - 180 };
		default:
			throw new Error(`There is no scenario ${name}.`);
	}
}

/** The older file, without machines, estimates and actions. */
export const older = (now: number) => ({
	version: 1,
	updatedAt: now,
	jobs: [
		{ id: ID(1), project: 'own/room-capture', kind: 'train-model', state: 'running', worker: 'node-b', reason: '', needs: ['gpu'], input: '123456abcdef', submittedAt: now - 700 },
		{ id: ID(2), project: 'sjel/rail', kind: 'check', state: 'queued', worker: null, reason: 'Waiting for node-b', needs: [], input: '123456abcdef', submittedAt: now - 200 },
		{ id: ID(3), project: 'sjel/docs', kind: 'check', state: 'passed', worker: 'node-a', reason: '', needs: [], input: '123456abcdef', submittedAt: now - 2000 }
	]
});

type Action = { id: string; expected: string; action: string };

/** Does to the invented queue what the broker does to its own. */
function apply(jobs: LiveJob[], { id, expected, action }: Action, now: number): LiveJob[] | string {
	const target = jobs.find((one) => one.id === id);
	if (!target || target.state !== expected) return 'changed';
	if (!target.actions.includes(action)) return 'unavailable';
	if (action === 'cancel') {
		target.state = 'cancelled';
		Object.assign(target, { endedAt: now, actions: [], position: null });
	} else if (action === 'retry') {
		target.actions = [];
		const position = 1 + jobs.filter(({ state }) => state === 'queued').length;
		jobs = [...jobs, job(now, 1000 + jobs.length, target.project, target.kind, 'queued', { submittedAt: now, position, waiting: [{ node: 'node-b', reason: 'busy' }], actions: ['cancel'] })];
	} else {
		const above = jobs.find(({ position }) => position === target.position! - 1);
		if (!above) return 'unavailable';
		[above.position, target.position] = [target.position, above.position];
	}
	return jobs;
}

if (import.meta.main) {
	const [folder, first = 'busy'] = process.argv.slice(2);
	if (!folder) throw new Error('Usage: bun test/queue.ts <folder> [scenario]');
	mkdirSync(folder, { recursive: true });
	const seconds = () => Date.now() / 1000;
	let name = first;
	let jobs: LiveJob[] | undefined;
	const write = () => {
		const now = seconds();
		const file = name === 'older' ? 'queue.json' : 'live.json';
		for (const other of ['queue.json', 'live.json']) if (other !== file || name === 'missing') rmSync(join(folder, other), { force: true });
		if (name === 'missing') return;
		const data = name === 'older' ? older(now) : { ...scenario(name, now), ...(jobs && { jobs }) };
		writeFileSync(join(folder, 'next'), JSON.stringify(data));
		renameSync(join(folder, 'next'), join(folder, file));
	};
	write();
	setInterval(write, 5000);
	const socket = join(folder, 'control.sock');
	rmSync(socket, { force: true });
	Bun.listen({
		unix: socket,
		socket: {
			async data(client, bytes) {
				await Bun.sleep(400);
				const next = apply(jobs ?? scenario(name, seconds()).jobs, JSON.parse(bytes.toString()) as Action, seconds());
				if (typeof next !== 'string') jobs = next;
				client.end(`${JSON.stringify(typeof next === 'string' ? { ok: false, error: next } : { ok: true })}\n`);
				setTimeout(write, 500);
			}
		}
	});
	for await (const line of console) {
		name = line.trim();
		jobs = undefined;
		write();
	}
}
