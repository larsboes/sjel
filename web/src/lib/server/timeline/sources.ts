/** The lanes of the timeline that the server knows. The browser reads the calendar itself, as on the other pages. */
import type { Database } from 'bun:sqlite';
import { between, dayNumber, point, type Item, type Source } from '#lib/calendar/timeline.js';
import { formatDuration, localTime } from '#lib/trips/time.js';
import { parseTime, ZONE } from '#lib/overview-time.js';
import { mainItems } from '#lib/trips/apply.js';
import { spanOf } from '#lib/trips/insights.js';
import { nameOf } from '#lib/trips/model.js';
import { backupDays } from '../overview/backups.js';
import type { health } from '../overview/health.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { recordTasks } from '../overview/tasks.js';
import { freshness } from '../overview/views.js';
import { OPEN_APPLICATION } from '../records/pages.js';
import { readAllShared } from '../records/store.js';
import { listTrips, readTrip } from '../trips/service.js';

const counted = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;
const capital = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);

/** The trips with dates. The journeys of a trip that is not over have their own times, because those cannot move. */
export function tripSource(db: Database, now: number): Source {
	try {
		const all = listTrips(db);
		const items = all.flatMap(({ id, title, status, start, end, timezone, sample, newer }): Item[] => {
			if (sample || newer || status === 'cancelled' || !start || !end) return [];
			const href = `/trips/${encodeURIComponent(id)}`;
			const from = dayNumber(start);
			const until = dayNumber(end) + 1;
			const trip: Item = {
				key: id, title, from, until, timed: false, href,
				detail: [capital(status), counted(until - from, 'day')].filter(Boolean).join(' · '),
				...(status === 'idea' && { state: 'open' as const })
			};
			if (end < localTime(now, timezone).date) return [trip];
			const { plan, places } = readTrip(db, id);
			const journeys = plan.days.flatMap((day) => day.date === null ? [] : mainItems(day).flatMap((item): Item[] => {
				const span = item.kind === 'transport' ? spanOf(plan, day, item) : null;
				if (!span) return [];
				const minutes = item.minutes ? formatDuration(item.minutes * 60_000) : '';
				return [{
					key: `${id} ${item.id}`, title: nameOf(item, places), ...between(span.start, span.end ?? span.start), timed: true, part: true,
					detail: [[item.location, item.destination].filter(Boolean).join(' → '), span.end === null ? minutes : '', title].filter(Boolean).join(' · '),
					href: `${href}?item=${encodeURIComponent(item.id)}`
				}];
			}));
			return [trip, ...journeys];
		});
		const unread = all.filter(({ newer }) => newer).length;
		return { items, known: true, note: unread ? `${counted(unread, 'trip')} from a newer version` : '' };
	} catch {
		// Without the error, because it can hold content of a trip.
		console.error('Cannot read the trips for the timeline.');
		return { items: [], known: false, note: 'Unavailable' };
	}
}

/** The deadlines of the applications that I did not send yet. They stand with the tasks, because both wait for me. */
const deadlines = (db: Database, today: string): Item[] =>
	readAllShared(db, 'applications').flatMap(({ id, name, fields: { status = 'idea', deadline } }) => {
		if (typeof deadline !== 'string' || !OPEN_APPLICATION.includes(String(status))) return [];
		const day = dayNumber(deadline);
		const late = deadline < today;
		return [{ key: id, title: name, from: day, until: day + 1, timed: false, href: `/applications/${encodeURIComponent(id)}`, detail: late ? 'Deadline over' : 'Deadline', ...(late && { state: 'late' as const }) }];
	});

/** The open tasks with a due date, from the app and from the vault, and the deadlines of applications. */
export function taskSource(db: Database, snapshots: SnapshotStore, now: number): Source {
	const today = localTime(now, ZONE).date;
	const vault = snapshots.get('tasks');
	const { state, age } = freshness('tasks', vault, now);
	const items = [...recordTasks(db), ...(vault.state === 'ok' ? vault.data.tasks : [])].flatMap(({ path, title, project, href, due, record }): Item[] => {
		if (!due) return [];
		const day = dayNumber(due);
		const late = due < today;
		return [{ key: record?.id ?? path, title, from: day, until: day + 1, timed: false, href, detail: [late && 'Overdue', project].filter(Boolean).join(' · '), ...(late && { state: 'late' as const }) }];
	});
	return { items: [...items, ...deadlines(db, today)], known: true, note: state === 'ok' ? '' : state === 'old' ? `Vault tasks from ${age}` : 'Without the vault' };
}

const CHECKS = 'Nightly checks';
const COPY = 'Mac copy';
/**
 * The jobs of the homelab that say when they ran. No source has the time of a planned run, so all of them are past.
 * The marker of the node is newer than the list from the Mac, and it counts only for a day that the list does not have.
 */
export function jobSource(snapshots: SnapshotStore, node: ReturnType<typeof health>, now: number): Source & { rows: string[] } {
	const backups = snapshots.get('backups');
	const nightly = snapshots.get('nightly');
	const [usb, copy] = node?.backups ?? [];
	const items: Item[] = [];
	const rows: string[] = [];
	const ran = (row: string, title: string, at: number, more: Partial<Item> = {}) =>
		items.push({ key: `${row} ${at}`, row, title, from: point(at), until: point(at), timed: true, detail: 'Done', href: '/', ...more });
	if (backups.state === 'ok') {
		const days = backupDays(backups.data.backups, now, [{ name: 'Web app', stamp: usb?.stamp ?? null }]);
		for (const [i, { name, runs }] of backups.data.backups.entries()) {
			rows.push(name);
			const times = runs.map(parseTime).filter((at) => at !== null && at <= now) as number[];
			const last = days[i]!.last;
			if (last !== null && !times.some((at) => Math.floor(point(at)) === Math.floor(point(last)))) times.push(last);
			for (const at of new Set(times)) ran(name, `${name} backup`, at);
			for (const date of days[i]!.missed) {
				const day = dayNumber(date);
				items.push({ key: `${name} ${date}`, row: name, title: `${name} backup`, from: day, until: day + 1, timed: false, state: 'missed', detail: 'Missed', href: '/' });
			}
		}
	}
	if (copy?.stamp && copy.stamp <= now) {
		rows.push(COPY);
		ran(COPY, COPY, copy.stamp);
	}
	const checked = nightly.state === 'ok' ? parseTime(nightly.data.generated) : null;
	if (nightly.state === 'ok' && checked !== null && checked <= now) {
		const { failed } = nightly.data;
		rows.push(CHECKS);
		ran(CHECKS, CHECKS, checked, { href: '/#nightly', ...(failed.length ? { state: 'failed', detail: `Failed: ${failed.join(', ')}` } : { detail: 'All passed' }) });
	}
	const missing = [backups.state !== 'ok' && 'backups', checked === null && 'checks'].filter(Boolean);
	return { items, rows, known: rows.length > 0, note: !rows.length ? 'Unavailable' : missing.length ? `Without ${missing.join(' and ')}` : '' };
}
