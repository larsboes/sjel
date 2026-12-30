import { Answers } from '#lib/memory/browser.svelte.js';
import { visibleEvents, type Schedule, type Shown } from './selection.js';

const REFRESH = 60_000;
/** The keys of the calendars that the owner hides. No event text is in the storage of the browser. */
const HIDDEN = 'sjel.calendar.hidden';
/** Shared by Home and the calendar, and only in the memory of this tab. */
const answers = new Answers<Schedule>(24);

/**
 * The events of some days from Google Calendar. While other days load, the last ones stay, and `busy` says so. When an
 * answer fails, the events of the same days stay with the time they are from.
 */
export class Agenda {
	schedule = $state.raw<Schedule>();
	/** The shown events belong to days that are not wanted any more. */
	busy = $state(false);
	message = $state('');
	/** The time of the shown answer, when the newest try failed. */
	oldFrom = $state<number | null>(null);
	checked = $state(0);
	hidden = $state.raw<string[]>([]);

	readonly calendars = $derived(this.schedule?.calendars ?? []);
	readonly selected = $derived(this.calendars.filter((c) => !this.hidden.includes(c.key)));
	readonly sources = $derived(new Map(this.selected.map((c) => [c.key, c.name])));
	readonly missing = $derived(this.selected.filter((c) => !c.available));

	events(day: Schedule['days'][number], after?: number, limit?: number): Shown[] {
		return visibleEvents(day.events, this.sources, after, limit);
	}

	/** Loads the days now and every minute, until the returned function runs. */
	watch(start: string, days: number, requireFresh = false): () => void {
		this.readFilter();
		const path = `/api/calendar?start=${start}&days=${days}`;
		const controller = new AbortController();
		const { signal } = controller;
		const show = (schedule: Schedule) => {
			this.schedule = schedule;
			this.checked = Date.now();
			this.busy = false;
			this.message = '';
			this.oldFrom = null;
		};
		const clear = (message: string) => {
			this.schedule = undefined;
			this.busy = false;
			this.oldFrom = null;
			this.message = message;
		};
		const refresh = async () => {
			try {
				const response = await fetch(path, { cache: 'no-store', signal: AbortSignal.any([signal, AbortSignal.timeout(17_000)]) });
				const refused = response.status === 403;
				if (!response.ok && !refused) throw new Error();
				const result = refused ? { state: 'refused' } : await response.json();
				if (signal.aborted) return;
				if (result.days) {
					answers.set(path, result);
					show(result);
				} else if (result.state === 'unavailable') throw new Error();
				else {
					// Without the right to read it, no old event stays on the screen.
					answers.clear();
					clear(refused ? 'Calendar unavailable.' : 'Google Calendar is not connected.');
				}
			} catch {
				if (signal.aborted) return;
				const known = answers.get(path);
				if (!known) return clear('Calendar unavailable.');
				show(known.value);
				this.oldFrom = known.at;
			}
		};
		const known = answers.get(path);
		if (known && !requireFresh) show(known.value);
		else if (this.schedule) this.busy = true;
		else this.message = 'Reading Google Calendar…';
		void refresh();
		const timer = setInterval(refresh, REFRESH);
		return () => {
			clearInterval(timer);
			controller.abort();
		};
	}

	readFilter = (): void => {
		try {
			const keys: unknown = JSON.parse(localStorage.getItem(HIDDEN) ?? '[]');
			if (Array.isArray(keys) && keys.every((key) => typeof key === 'string')) this.hidden = keys;
		} catch { /* Filtering also works without storage. */ }
	};
	changedElsewhere = (event: StorageEvent): void => {
		if (!event.key || event.key === HIDDEN) this.readFilter();
	};
	hide(keys: string[]): void {
		this.hidden = keys;
		try {
			if (keys.length) localStorage.setItem(HIDDEN, JSON.stringify(keys));
			else localStorage.removeItem(HIDDEN);
		} catch { /* Keep this selection until the view closes. */ }
	}
}
