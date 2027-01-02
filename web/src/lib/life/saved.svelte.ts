import { refreshAll } from '$app/navigation';
import { send } from '#lib/records/send.js';
import type { HoursEdit, NextTask } from '#lib/server/records/edit.js';
import { nextText } from '#lib/tasks/repeat.js';

type Kind = 'goals' | 'pins' | 'tasks' | 'projects' | 'events' | 'places';
export type Edit = { id: string; revision: string; name?: string; text?: string; values?: Record<string, unknown> };

/** Sends the changes of one page and holds what `Notice` says about the last one. */
export class Saved {
	message = $state('');
	batch = $state('');
	busy = $state(false);

	/** The new state is on the page when this ends. One change at a time, because each one needs the revision before it. */
	private async run(method: 'POST' | 'PATCH' | 'PUT' | 'DELETE', path: string, body: object, done: string): Promise<boolean> {
		if (this.busy) return false;
		this.busy = true;
		try {
			const answer = await send<{ batch: string; next?: NextTask[] }>(method, `/api/${path}`, body);
			const failed = 'problem' in answer;
			this.message = failed ? answer.problem : done && done + nextText(answer.done.next);
			this.batch = failed || !done ? '' : answer.done.batch;
			if (!failed || answer.stale) await refreshAll();
			return !failed;
		} finally {
			this.busy = false;
		}
	}
	change = (kind: Kind, edits: Edit[], done: string) => this.run('PATCH', `records/${kind}`, { edits }, done);
	add = (kind: Kind, record: { id: string; name: string; values: Record<string, unknown> }, done: string) => this.run('POST', `records/${kind}`, record, done);
	remove = (kind: Kind, { id, revision }: Edit, done: string) => this.run('DELETE', `records/${kind}/${encodeURIComponent(id)}`, { revision }, done);
	hours = (days: HoursEdit[], done: string) => this.run('PUT', 'calendar/hours', { days }, done);
}

export const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
