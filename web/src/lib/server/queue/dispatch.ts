import { parseJson } from '../body.js';
import { exactly, filled, list, nullable, number, object, text, type Of } from '../shape.js';

/** After this many seconds, data of the broker is no longer live. */
export const MAX_AGE = 30;
export const MAX_BYTES = 256 * 1024;
const groups = {
	queued: 'active',
	running: 'active',
	cancelling: 'active',
	passed: 'recent',
	failed: 'recent',
	interrupted: 'recent',
	expired: 'recent',
	cancelled: 'recent',
	timeout: 'recent'
} as const;

export function isState(value: string): value is keyof typeof groups {
	return Object.hasOwn(groups, value);
}

// Only project names use a slash, between group and project. Reject paths and multiline diagnostics.
export function label(value: string): boolean {
	return !/[\p{Cc}\p{Zl}\p{Zp}\\/]/u.test(value);
}

export function projectName(value: string): boolean {
	return value.split('/').every(
		(part) => label(part) && part === part.trim() && !['', '.', '..', '~'].includes(part) && !part.endsWith(':')
	);
}

const job = object({
	id: filled,
	project: filled,
	kind: filled,
	state: filled,
	worker: nullable(filled),
	reason: text,
	needs: list(filled),
	input: filled,
	submittedAt: nullable(number)
});
const overview = object({ version: exactly(1), updatedAt: number, jobs: list(job) });
type Job = Of<typeof job>;
type Queue = { expiresAt: number; active: Job[]; recent: Job[] };
export type Dispatch = { checkedAt: number; updatedAt: number; queue: Queue | null } | null;

/**
 * Reads `queue.json`, which has no machines, estimates or actions. `live.ts` uses it while the broker writes no `live.json`.
 * A stale heartbeat gives the last contact time but no jobs. Only a fresh queue can be idle.
 */
export async function readDispatch(
	file: string,
	now = () => Date.now() / 1000
): Promise<Dispatch> {
	try {
		const bytes = await Bun.file(file).slice(0, MAX_BYTES + 1).bytes();
		if (bytes.length > MAX_BYTES) return null;
		const { updatedAt, jobs } = overview(parseJson(bytes), '');
		const checkedAt = now();
		if (updatedAt < 0 || updatedAt > checkedAt || jobs.length > 64) return null;

		const queue: Queue = { expiresAt: updatedAt + MAX_AGE, active: [], recent: [] };
		const ids = new Set<string>();
		for (const item of jobs) {
			const { id, input, state, submittedAt, project, kind, worker, reason, needs } = item;
			if (
				!isState(state) ||
				!/^[a-f0-9]{32}$/.test(id) ||
				ids.has(id) ||
				!/^[a-f0-9]{12}$/.test(input) ||
				(submittedAt !== null && (submittedAt < 0 || submittedAt > checkedAt)) ||
				!projectName(project) ||
				![kind, worker ?? '', reason, ...needs].every(label)
			) return null;
			ids.add(id);
			queue[groups[state]].push(item);
		}
		if (queue.recent.length > 6) return null;
		return { checkedAt, updatedAt, queue: checkedAt > queue.expiresAt ? null : queue };
	} catch {
		// File and parse errors can include private paths or content.
		return null;
	}
}
