/** What the Queue page and Home share to act on a job. */
import type { Action, Job, Problem } from './model.js';

/** The broker writes the list again a moment after its answer. */
export const FOLLOW_MS = 2000;
export const PROBLEMS: Record<Problem, string> = {
	changed: 'The job changed in the meantime, so nothing was done.',
	unavailable: 'This is not possible for the job now.',
	off: 'The queue takes no actions now. Nothing was done.',
	timeout: 'No answer from the queue. The list shows whether it worked.',
	offline: 'No connection. The list shows whether it worked.',
	failed: 'The queue did not accept this.'
};
export const DONE: Record<Action, string> = {
	cancel: 'Cancel was sent.',
	retry: 'A new job was added to the queue.',
	'move-up': 'The job moved up.'
};

/** The broker checks the state that the owner saw. So an action never hits a job that moved on. */
export async function send({ id, state }: Job, action: Action): Promise<Problem | null> {
	try {
		const response = await fetch('/api/queue/actions', {
			method: 'POST',
			headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
			body: JSON.stringify({ id, expected: state, action }),
			signal: AbortSignal.timeout(8000)
		});
		if (response.ok) return null;
		return ((await response.json()) as { error?: Problem }).error ?? 'failed';
	} catch {
		return 'offline';
	}
}
