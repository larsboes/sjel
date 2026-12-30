import type { Relation } from './relations.js';
import type { ExploreData } from './types.js';

type Edit = { from: string; to: string; relation: string; active: boolean; revision: number };
export type Linked = ExploreData & { edits: Edit[]; filmDate: string };
const endpoint = (people: boolean) => (people ? '/api/records/people/explore' : '/api/explore');

/**
 * The records of Explore in the browser: people only after `showPeople`, and the links that the owner adds and removes.
 * `hidePeople` drops the answer with the people at once, before anything else is asked.
 */
export class Links {
	/** Null: the data of the page itself is still right. */
	loaded = $state.raw<Linked | null>(null);
	people = $state(false);
	busy = $state(false);
	error = $state('');
	undo = $state.raw<Edit>();
	#request: AbortController | undefined;
	#page: () => Linked;

	constructor(page: () => Linked) {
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
	async #run(work: () => Promise<void>) {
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
	showPeople = () => this.#run(() => this.#load(true));
	hidePeople() {
		this.#request?.abort();
		if (!this.people) return;
		this.people = false;
		this.loaded = null;
		this.undo = undefined;
	}
	connect(from: string, to: string, relation: Relation, active = true) {
		const old = this.data.edits.find((edit) => edit.from === from && edit.to === to && edit.relation === relation);
		return this.#save({ from, to, relation, active, revision: old?.revision ?? 0 });
	}
	takeBack = () => this.undo && this.#save(this.undo);
	#save = (edit: Edit) =>
		this.#run(async () => {
			const { people } = this;
			const response = await fetch(endpoint(people), {
				method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' }, body: JSON.stringify(edit)
			});
			const answer = (await response.json()) as { revision: number; error?: string };
			if (response.ok) this.undo = { ...edit, active: !edit.active, revision: answer.revision };
			// People that went away meanwhile stay away.
			await this.#load(people && this.people);
			if (!response.ok) throw new Error(answer.error || 'Could not save this link.');
		});
}
