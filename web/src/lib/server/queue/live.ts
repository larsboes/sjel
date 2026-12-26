/** Reads what the job broker of the homelab reports. The page gets one shape, whichever of the two files exists. */
import { join } from 'node:path';
import { ACTIONS, type Action, type Job, type Node, type Report } from '#lib/queue/model.js';
import { parseJson } from '../body.js';
import { exactly, filled, flag, integer, list, nullable, number, object, text } from '../shape.js';
import { isState, label, MAX_AGE, MAX_BYTES, projectName, readDispatch, type Dispatch } from './dispatch.js';

/** The sample of a machine comes every 15 to 30 seconds, and counts as old after this many. */
const MAX_SAMPLE_AGE = 120;
const MAX_JOBS = 256;
const MAX_NODES = 16;

const node = object({
	name: filled,
	platform: text,
	state: filled,
	sampledAt: nullable(number),
	threads: nullable(number),
	load: nullable(number),
	temperatureC: nullable(number),
	memoryMb: nullable(number),
	freeMemoryMb: nullable(number),
	slots: nullable(integer),
	blocked: nullable(filled),
	game: nullable(flag),
	ci: nullable(flag)
});
const job = object({
	id: filled,
	project: filled,
	kind: filled,
	state: filled,
	node: nullable(filled),
	platforms: list(filled),
	needs: list(filled),
	position: nullable(integer),
	waiting: list(object({ node: filled, reason: filled })),
	submittedAt: nullable(number),
	startedAt: nullable(number),
	endedAt: nullable(number),
	estimate: nullable(object({ node: filled, startAt: number, endAt: number })),
	reason: text,
	actions: list(filled)
});
const live = object({
	version: exactly(1),
	updatedAt: number,
	limits: object({ holdC: number, stopC: number }),
	nodes: list(node),
	jobs: list(job)
});

const isAction = (value: string): value is Action => (ACTIONS as readonly string[]).includes(value);
const unique = (values: string[]) => new Set(values).size === values.length;

function parse(bytes: Uint8Array, checkedAt: number): Report {
	const { updatedAt, limits, nodes, jobs } = live(parseJson(bytes), '');
	if (updatedAt < 0 || updatedAt > checkedAt || jobs.length > MAX_JOBS || nodes.length > MAX_NODES) return null;
	if (!unique(jobs.map(({ id }) => id)) || !unique(nodes.map(({ name }) => name))) return null;

	for (const { name, platform, state, blocked } of nodes)
		if (![name, platform, state, blocked ?? ''].every(label)) return null;
	for (const item of jobs) {
		const { id, project, kind, state, reason, needs, platforms, waiting, submittedAt, estimate } = item;
		const texts = [kind, state, item.node ?? '', reason, estimate?.node ?? '', ...needs, ...platforms];
		if (
			!/^[a-f0-9]{32}$/.test(id) ||
			!projectName(project) ||
			![...texts, ...waiting.flatMap((one) => [one.node, one.reason])].every(label) ||
			[submittedAt, item.startedAt, item.endedAt, estimate?.startAt ?? 0].some((time) => time !== null && time < 0) ||
			(submittedAt !== null && submittedAt > checkedAt) ||
			(estimate && estimate.endAt < estimate.startAt)
		)
			return null;
	}

	const expiresAt = updatedAt + MAX_AGE;
	if (checkedAt > expiresAt) return { checkedAt, updatedAt, queue: null };
	return {
		checkedAt,
		updatedAt,
		queue: {
			expiresAt,
			limits,
			nodes: nodes.map((item): Node => {
				// The clock of a machine can differ a little. A sample from far in the future says nothing about its age.
				const known = item.sampledAt !== null && item.sampledAt <= updatedAt + MAX_AGE;
				const sampledAt = known ? Math.min(item.sampledAt!, updatedAt) : null;
				return { ...item, sampledAt, freshUntil: sampledAt === null ? 0 : sampledAt + MAX_SAMPLE_AGE };
			}),
			// The control route accepts only states that it knows, so a job in a new state has no buttons.
			jobs: jobs.map((item): Job => ({ ...item, actions: isState(item.state) ? item.actions.filter(isAction) : [] }))
		}
	};
}

function fromDispatch(report: Dispatch): Report {
	if (!report?.queue) return report && { ...report, queue: null };
	const { expiresAt, active, recent } = report.queue;
	const jobs = [...active, ...recent].map(({ worker, input: _, ...rest }): Job => ({
		...rest,
		node: worker,
		platforms: [],
		position: null,
		waiting: [],
		startedAt: null,
		endedAt: null,
		estimate: null,
		actions: []
	}));
	return { ...report, queue: { expiresAt, limits: null, nodes: [], jobs } };
}

/** Stale data gives only the time of the last contact. `null` means that there is nothing readable. */
export async function readQueue(
	folder = process.env.SJEL_QUEUE_DIR || '/run/dispatch-overview',
	now = () => Date.now() / 1000
): Promise<Report> {
	try {
		const bytes = await Bun.file(join(folder, 'live.json')).slice(0, MAX_BYTES + 1).bytes();
		return bytes.length > MAX_BYTES ? null : parse(bytes, now());
	} catch (error) {
		// Only a missing file means an older broker. A file that cannot be read must not look like one.
		if ((error as { code?: unknown }).code === 'ENOENT') return fromDispatch(await readDispatch(join(folder, 'queue.json'), now));
		// The errors can include private paths or content.
		return null;
	}
}
