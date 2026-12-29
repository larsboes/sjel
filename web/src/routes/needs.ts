import type { Job } from '#lib/queue/model.js';
import { needsOwner } from '#lib/queue/view.js';
import type { Fix, Freshness, security } from '#lib/server/overview/views.js';

type Decision = ReturnType<typeof security>['items'][number];
export type Need =
	| { kind: 'decision'; id: string; decision: Decision }
	| { kind: 'update'; id: string; fix: Fix }
	| { kind: 'nightly'; id: string; failed: string[]; age: Freshness }
	| { kind: 'job'; id: string; job: Job };

/** First a failed nightly check and anything urgent or critical, then failed jobs and updates of high severity, then the rest. */
function rank(need: Need): number {
	if (need.kind === 'nightly') return 0;
	if (need.kind === 'job') return 1;
	if (need.kind === 'decision') return need.decision.urgent ? 0 : 2;
	return { critical: 0, high: 1 }[need.fix.severity] ?? 2;
}

/** One list of everything that waits for the owner. Equal ones keep the order of their source. */
export function needsOf(found: { items: Decision[]; fixes: Fix[] } | null, jobs: Job[], now: number, nightly?: { failed: string[]; age: Freshness } | null): Need[] {
	const all: Need[] = [
		...(found?.items ?? []).map((decision): Need => ({ kind: 'decision', id: decision.id, decision })),
		...(found?.fixes ?? []).map((fix): Need => ({ kind: 'update', id: `${fix.package}@${fix.latest}`, fix })),
		...needsOwner(jobs, now).map((job): Need => ({ kind: 'job', id: job.id, job }))
	];
	if (nightly?.failed.length) all.unshift({ kind: 'nightly', id: 'nightly', ...nightly });
	return all.sort((a, b) => rank(a) - rank(b));
}
