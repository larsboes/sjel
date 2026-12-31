import { dateOf } from '#lib/calendar/timeline.js';
import { Agenda, MESSAGES, pathOf, readDays, remembered } from '../agenda.svelte.js';
import type { Schedule } from '../selection.js';
import { joinWeeks } from './events.js';

/** Many weeks can be in sight, and each is a request of its own to Google. So a week stays longer than in the other views. */
const FRESH = 5 * 60_000;
/** A week that failed comes again with the next look. */
const LOOK = 60_000;
/** The reader on the node answers this many at the same time. */
const TOGETHER = 2;

type Week = { schedule: Schedule | null; oldFrom: number | null; at: number };

/** The events of the weeks in sight. A week is a Monday as a number of days since 1970. */
export class Horizon extends Agenda {
	#weeks = $state.raw(new Map<number, Week>());
	#wanted: number[] = [];
	#reading = new Set<number>();
	#controller = new AbortController();

	/** Reads what is wanted, until the returned function runs. */
	open(): () => void {
		this.readFilter();
		this.#controller = new AbortController();
		this.#read();
		const timer = setInterval(() => this.#read(), LOOK);
		return () => {
			clearInterval(timer);
			this.#controller.abort();
			this.#reading = new Set();
		};
	}

	/** Reads these weeks too, the first one first. */
	want(mondays: number[]): void {
		this.#wanted = mondays;
		for (const monday of mondays) {
			const known = this.#weeks.has(monday) ? undefined : remembered(pathOf(dateOf(monday), 7));
			if (known) this.#keep(monday, { schedule: known.value, oldFrom: null, at: known.at });
		}
		this.#show();
		this.#read();
	}

	stateOf(monday: number): 'ok' | 'reading' | 'failed' {
		const week = this.#weeks.get(monday);
		return week ? (week.schedule ? 'ok' : 'failed') : 'reading';
	}

	#keep(monday: number, week: Week): void {
		this.#weeks = new Map(this.#weeks).set(monday, week);
	}

	#isDue(monday: number): boolean {
		const week = this.#weeks.get(monday);
		if (this.#reading.has(monday)) return false;
		return !week || Date.now() - week.at > (week.schedule && week.oldFrom === null ? FRESH : LOOK / 2);
	}

	#read(): void {
		const { signal } = this.#controller;
		if (signal.aborted) return;
		while (this.#reading.size < TOGETHER) {
			const monday = this.#wanted.find((one) => this.#isDue(one));
			if (monday === undefined) return;
			this.#reading.add(monday);
			void readDays(pathOf(dateOf(monday), 7), signal).then((answer) => {
				if (!answer) return;
				this.#reading.delete(monday);
				const at = Date.now();
				if (answer.state === 'ok') this.#keep(monday, { schedule: answer.schedule, oldFrom: answer.oldFrom, at });
				else if (answer.state === 'unavailable') {
					const last = this.#weeks.get(monday);
					this.#keep(monday, { schedule: last?.schedule ?? null, oldFrom: last?.schedule ? (last.oldFrom ?? last.at) : null, at });
				}
				// The other weeks would get the same answer, and no old event stays.
				else this.#weeks = new Map(this.#wanted.map((one) => [one, { schedule: null, oldFrom: null, at }]));
				this.checked = at;
				this.#show(answer.state === 'ok' ? undefined : MESSAGES[answer.state]);
				this.#read();
			});
		}
	}

	#show(message = this.message): void {
		this.schedule = joinWeeks([...this.#weeks.values()].flatMap(({ schedule }) => schedule ?? []));
		const old = this.#wanted.flatMap((monday) => this.#weeks.get(monday)?.oldFrom ?? []);
		this.oldFrom = old.length ? Math.min(...old) : null;
		this.message = this.schedule ? '' : message || MESSAGES.reading;
	}
}
