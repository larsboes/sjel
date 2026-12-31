import { applyOperations, ChangeError } from '../apply.js';
import { impactOf } from '../insights.js';
import type { Operation, PackingChange, Place, TripView } from '../model.js';

export type Notice = { id: number; text: string; details: string[]; undo: boolean; problem: boolean };

const NO_CONNECTION = 'No connection to the server. Nothing was saved.';

export async function send<T>(path: string, body: unknown = {}, method: 'POST' | 'PATCH' | 'DELETE' = 'POST'): Promise<T> {
	let response: Response;
	try {
		response = await fetch(path, {
			method,
			headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
			body: JSON.stringify(body),
			signal: AbortSignal.timeout(15_000)
		});
	} catch {
		throw new Error(NO_CONNECTION);
	}
	const answer = (await response.json().catch(() => null)) as { error?: string } | null;
	if (response.ok && answer) return answer as T;
	throw Object.assign(new Error(answer?.error ?? 'The server did not save this.'), { status: response.status });
}

/**
 * Holds the trip of the page. A change shows at once and goes to the server right away. When the server refuses
 * it, or cannot be reached, the page goes back to what is stored. No change waits for a later connection.
 */
export class Planner {
	view = $state.raw() as TripView;
	saving = $state(0);
	notice = $state.raw<Notice>();
	readonly readonly = $derived.by(() => this.view.locked !== null || this.#offline());
	/** What the server has stored. */
	#stored = $state.raw() as TripView;
	#queue: Promise<unknown> = Promise.resolve();
	/** The revisions before each change of this page, for undo. */
	#undo: { revision: number; next: number }[] = [];
	#offline: () => boolean;
	/** Counts the refused changes. A change that was made on top of one is refused too. */
	#failures = 0;

	/** Changes with every save. */
	get stored(): TripView {
		return this.#stored;
	}

	constructor(view: TripView, offline: () => boolean) {
		this.view = this.#stored = view;
		this.#offline = offline;
	}

	/** The page loaded the trip again. A change that is on its way wins. */
	refresh(view: TripView): void {
		if (this.saving) return;
		this.view = this.#stored = view;
	}

	say(text: string, more: Partial<Notice> = {}): void {
		this.notice = { id: (this.notice?.id ?? 0) + 1, text, details: [], undo: false, problem: false, ...more };
	}

	/** The plan after these operations, or the reason why it is not allowed. */
	preview(operations: Operation[]) {
		return applyOperations(this.view.plan, operations);
	}

	/** Null when it is saved, else the reason why not. `places` are the ones that the plan did not use before. */
	async change(summary: string, operations: Operation[], { places = [], quiet = false }: { places?: Place[]; quiet?: boolean } = {}): Promise<string | null> {
		let plan: TripView['plan'];
		try {
			plan = this.preview(operations);
		} catch (error) {
			if (!(error instanceof ChangeError)) throw error;
			if (!quiet) this.say(error.message, { problem: true });
			return error.message;
		}
		const details = impactOf(this.view.plan, plan);
		this.view = {
			...this.view,
			plan,
			places: { ...this.view.places, ...Object.fromEntries(places.map((p) => [p.id, p])) }
		};
		return this.#save(async () => {
			const base_revision = this.#stored.revision;
			const id = encodeURIComponent(this.view.id);
			const view = await send<TripView>(`/api/trips/${id}/changes`, { base_revision, summary, operations });
			this.#undo.push({ revision: base_revision, next: view.revision });
			this.say(summary, { details, undo: true });
			return view;
		}, quiet);
	}

	async undo(): Promise<void> {
		await this.#queue;
		const last = this.#undo.pop();
		if (!last) return;
		await this.#save(async () => {
			const base_revision = this.#stored.revision;
			if (base_revision !== last.next) throw new Error('The trip was changed somewhere else, so there is nothing to undo.');
			const id = encodeURIComponent(this.view.id);
			const view = await send<TripView>(`/api/trips/${id}/restore`, { base_revision, revision: last.revision });
			// The step before continues from the restored revision.
			const before = this.#undo.at(-1);
			if (before) before.next = view.revision;
			this.say('Undone', { undo: !!before, details: impactOf(this.#stored.plan, view.plan) });
			return view;
		});
	}

	/** A tick needs no revision. The server sets only this line. */
	async pack(change: PackingChange, view: Partial<TripView>): Promise<string | null> {
		this.view = { ...this.view, ...view };
		return this.#save(async () => {
			const id = encodeURIComponent(this.view.id);
			const packed = await send<Pick<TripView, 'packing' | 'gear'>>(`/api/trips/${id}/packing`, change);
			return { ...this.#stored, ...packed };
		});
	}

	/** Takes a wrong arrival away or brings it back. It needs no revision either. */
	async arrival(item: string, arrived_at: string, removed: boolean): Promise<string | null> {
		return this.#save(async () => {
			const change = { trip_id: this.view.id, item_id: item, arrived_at, removed };
			return { ...this.#stored, ...(await send<Pick<TripView, 'arrivals'>>('/api/trips/arrivals', change, 'PATCH')) };
		});
	}

	#save(work: () => Promise<TripView>, quiet = false): Promise<string | null> {
		this.saving++;
		const failures = this.#failures;
		const run = this.#queue.then(async () => {
			try {
				if (failures !== this.#failures) throw new Error('The change before this one was not saved, so this one was not saved either.');
				this.#stored = await work();
				// The newest state shows only when no later change waits.
				if (this.saving === 1) this.view = this.#stored;
				return null;
			} catch (error) {
				this.#failures++;
				const { message, status } = error as Error & { status?: number };
				if (status === 409) await this.#reload();
				this.view = this.#stored;
				if (!quiet || status === 409) this.say(message, { problem: true });
				return message;
			} finally {
				this.saving--;
			}
		});
		this.#queue = run;
		return run;
	}

	/** After a conflict, the page shows what is stored now. */
	async #reload(): Promise<void> {
		try {
			const response = await fetch(`/api/trips/${encodeURIComponent(this.view.id)}`, { cache: 'no-store' });
			if (response.ok) this.#stored = (await response.json()) as TripView;
			this.#undo = [];
		} catch {
			// The stored state of before stays. The next change is refused again and says so.
		}
	}
}
