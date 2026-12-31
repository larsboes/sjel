import { Answers } from '#lib/memory/browser.svelte.js';
import { visibleEvents, type Schedule, type Shown } from './selection.js';

const REFRESH = 60_000;
/** The keys of the calendars that the owner hides. No event text is in the storage of the browser. */
const HIDDEN = 'sjel.calendar.hidden';
/** Shared by Home and the calendar, and only in the memory of this tab. */
const answers = new Answers<Schedule>(24);

export const pathOf = (start: string, days: number) => `/api/calendar?start=${start}&days=${days}`;
/** The last answer for these days in this tab. */
export const remembered = (path: string) => answers.get(path);

type Answer =
	/** `oldFrom` is the time of the answer when the newest try failed. */
	| { state: 'ok'; schedule: Schedule; oldFrom: number | null }
	| { state: 'refused' | 'disconnected' | 'unavailable' };

/** Asks for some days. Null when `signal` stopped it. */
export async function readDays(path: string, signal: AbortSignal): Promise<Answer | null> {
	try {
		const response = await fetch(path, { cache: 'no-store', signal: AbortSignal.any([signal, AbortSignal.timeout(17_000)]) });
		const refused = response.status === 403;
		if (!response.ok && !refused) throw new Error();
		const result = refused ? { state: 'refused' } : await response.json();
		if (signal.aborted) return null;
		if (result.days) {
			answers.set(path, result);
			return { state: 'ok', schedule: result, oldFrom: null };
		}
		if (result.state === 'unavailable') throw new Error();
		// Without the right to read it, no old event stays on the screen.
		answers.clear();
		return { state: refused ? 'refused' : 'disconnected' };
	} catch {
		if (signal.aborted) return null;
		const known = answers.get(path);
		return known ? { state: 'ok', schedule: known.value, oldFrom: known.at } : { state: 'unavailable' };
	}
}

/** What the page says when it has no events. */
export const MESSAGES = { refused: 'Calendar unavailable.', disconnected: 'Google Calendar is not connected.', unavailable: 'Calendar unavailable.', reading: 'Reading Google Calendar…' };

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
		const path = pathOf(start, days);
		const controller = new AbortController();
		const show = (schedule: Schedule, oldFrom: number | null = null) => {
			this.schedule = schedule;
			this.checked = Date.now();
			this.busy = false;
			this.message = '';
			this.oldFrom = oldFrom;
		};
		const refresh = async () => {
			const answer = await readDays(path, controller.signal);
			if (!answer) return;
			if (answer.state === 'ok') return show(answer.schedule, answer.oldFrom);
			this.schedule = undefined;
			this.busy = false;
			this.oldFrom = null;
			this.message = MESSAGES[answer.state];
		};
		const known = remembered(path);
		if (known && !requireFresh) show(known.value);
		else if (this.schedule) this.busy = true;
		else this.message = MESSAGES.reading;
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
