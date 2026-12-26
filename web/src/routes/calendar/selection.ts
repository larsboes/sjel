import type { agenda } from '#lib/server/overview/calendar.js';

export type Schedule = ReturnType<typeof agenda>;
type Events = Schedule['days'][number]['events'];

export type Shown = Events[number] & { names: string[] };

/** Merge copies after filtering so a hidden calendar never supplies a title or link. */
export function visibleEvents(events: Events, sources: Map<string, string>, after?: number, limit = Infinity) {
	const rows: Shown[] = [];
	const copies = new Map<number, (typeof rows)[number]>();
	for (const event of events) {
		if (after !== undefined && event.until <= after) continue;
		const name = event.source === null ? 'Primary' : sources.get(event.source);
		if (!name) continue;
		const copy = event.occurrence === null ? undefined : copies.get(event.occurrence);
		if (copy) {
			copy.names.push(name);
			continue;
		}
		const row = { ...event, names: [name] };
		rows.push(row);
		if (event.occurrence !== null) copies.set(event.occurrence, row);
	}
	return rows.slice(0, limit);
}
