import type { currentTrip } from '#lib/server/trips/service.js';
import type { Shown } from './calendar/selection.js';

export type Current = NonNullable<ReturnType<typeof currentTrip>>;
type Next = NonNullable<NonNullable<Current['today']>['next']>;
export type Moment =
	| { kind: 'event'; start: number; running: boolean; event: Shown }
	/** `start` is null when the trip gives no time for it. */
	| { kind: 'stop'; start: number | null; running: boolean; stop: Next };

/** What happens now or next, from the trip and the calendar together. What runs comes first, and what has no time comes last. */
export function moments(stop: Next | null | undefined, events: Shown[], now: number): Moment[] {
	const all: Moment[] = [
		...(stop ? [{ kind: 'stop' as const, start: stop.start, running: stop.running, stop }] : []),
		...events.filter((event) => !event.allDay && event.until > now).map((event) => ({ kind: 'event' as const, start: event.from, running: event.from <= now, event }))
	];
	return all.sort((a, b) => Number(b.running) - Number(a.running) || (a.start ?? Infinity) - (b.start ?? Infinity) || 0);
}

const NEAR = 3 * 60 * 60_000;
/** What runs or starts within hours leads the page. The rest of the week only gets a line. */
export const isNear = ({ running, start }: Moment, now: number) => running || (start !== null && start - now < NEAR);
