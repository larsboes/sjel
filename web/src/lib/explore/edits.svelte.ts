import { send } from '#lib/records/send.js';
import type { Answer } from './offers.js';
import type { Relation } from './relations.js';
import type { ExploreData } from './types.js';

type Edit = { from: string; to: string; relation: string; active: boolean; revision: number };
export type Linked = ExploreData & { edits: Edit[]; filmDate: string };
/** An action of the model for one record, ready to send. */
export type Act = { address: string; action: string; body: { kind: string; id: string; revision: string; values: Record<string, string> } };
/** What was saved, and how it goes back. `private`: it can be about a person. */
type Notice = { title: string; text?: string; back?: () => Promise<void>; private?: boolean };
const endpoint = (people: boolean) => (people ? '/api/records/people/explore' : '/api/explore');

/**
 * The records of Explore in the browser: people only after `showPeople`, the links that the owner adds and removes, and
 * the actions on a record. `hidePeople` drops the answer with the people at once, before anything else is asked.
 */
export class Links {
	/** Null: the data of the page itself is still right. */
	loaded = $state.raw<Linked | null>(null);
	people = $state(false);
	busy = $state(false);
	error = $state('');
	notice = $state.raw<Notice>();
	#request: AbortController | undefined;
	#page: () => Linked;
	/** The data of the page is older than a change that was saved here. */
	#changed = false;

	constructor(page: () => Linked, private inventory?: { edits: () => Edit[]; refresh: () => Promise<void> }) {
		this.#page = page;
	}
	get data(): Linked {
		return this.loaded ?? this.#page();
	}
	async #load(people: boolean) {
		this.#request?.abort();
		const request = (this.#request = new AbortController());
		const response = await fetch(endpoint(people), { cache: 'no-store', signal: request.signal });
		if (!response.ok) throw new Error('Cannot load the records. Check the connection and try again.');
		const answer = (await response.json()) as Linked;
		if (request.signal.aborted) return;
		this.loaded = answer;
		this.people = people;
	}
	/** One request at a time, with its problem in `error`. */
	async run(work: () => Promise<void>) {
		if (this.busy) return;
		this.busy = true;
		this.error = '';
		try {
			await work();
		} catch (error) {
			if ((error as Error).name !== 'AbortError') this.error = (error as Error).message;
		} finally {
			this.busy = false;
		}
	}
	showPeople = () => this.run(() => this.#load(true));
	hidePeople() {
		this.#request?.abort();
		if (!this.people) return;
		this.people = false;
		this.loaded = null;
		if (this.notice?.private) this.notice = undefined;
		// A page that goes away can stop this. Then nobody needs it.
		if (this.#changed) void this.#load(false).catch(() => {});
	}
	/** People that went away meanwhile stay away. */
	async #saved(people: boolean) {
		this.#changed = true;
		await this.#load(people && this.people);
	}
	connect(from: string, to: string, relation: Relation, active = true) {
		const edits = relation === 'about' && this.inventory ? this.inventory.edits() : this.data.edits;
		const old = edits.find((edit) => edit.from === from && edit.to === to && edit.relation === relation);
		return this.#save({ from, to, relation, active, revision: old?.revision ?? 0 });
	}
	#save = (edit: Edit) =>
		this.run(async () => {
			const { people } = this;
			const answer = await send<{ revision: number }>('POST', endpoint(people), edit);
			if ('done' in answer)
				this.notice = {
					title: edit.active ? 'Link saved' : 'Link removed',
					back: () => this.#save({ ...edit, active: !edit.active, revision: answer.done.revision }),
					private: people
				};
			if (edit.relation === 'about' && this.inventory) await this.inventory.refresh();
			else await this.#saved(people);
			if ('problem' in answer) throw new Error(answer.problem);
		});

	/** Saves an action that the owner saw as a preview. The answer is the problem, or nothing when it is saved. */
	async act({ address, action, body }: Act, title: string, text: string): Promise<{ problem: string; stale: boolean } | undefined> {
		if (this.busy) return { problem: 'The change before is not finished. Try again.', stale: false };
		let problem: { problem: string; stale: boolean } | undefined;
		await this.run(async () => {
			const answer = await send<Answer>('POST', `${address}/${action}`, { ...body, preview: false });
			if ('problem' in answer) problem = answer;
			else {
				const { undo } = answer.done;
				this.notice = { title, text, back: undo ? () => this.#takeBack(`${address}/${undo.action}`, undo.body, title) : undefined };
			}
			// After a refusal too, so that the page shows what the record has now.
			if (!problem || problem.stale) await this.#saved(this.people);
		});
		return problem;
	}
	#takeBack = (address: string, body: object, title: string) =>
		this.run(async () => {
			const answer = await send<Answer>('POST', address, body);
			if ('problem' in answer) throw new Error(answer.problem);
			const kept = !answer.done.changes.length;
			this.notice = { title, text: kept ? 'It changed again since, so it keeps the newer values.' : 'Back as before' };
			await this.#saved(this.people);
		});
}
