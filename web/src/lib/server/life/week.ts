import type { Database } from 'bun:sqlite';
import { ZONE } from '#lib/overview-time.js';
import { addDays, localTime, moment } from '#lib/trips/time.js';
import { RequestError } from '../body.js';
import { hashOf } from '../records/import.js';
import { checked } from '../records/requests.js';
import { readShared } from '../records/store.js';
import { filled, flag, object } from '../shape.js';

type Mark = { at: string; record: number; trips: Record<string, number> };
type State = { current: Mark | null; previous?: Mark | null; revision: string };
type Entry = { kind: string; title: string; href: string; detail: string; at: string; edits: number; done: boolean };
type Edit = { id: number; kind: 'tasks' | 'goals'; record_id: string; changed_at: string; before: string | null };
type Trip = { trip_id: string; revision: number; saved_at: string; summary: string; title: string; start: string | null; end: string | null };

const key = (login: string) => 'life.review.' + hashOf(login);
function state(db: Database, login: string): State {
	const row = db.query<{ value: string }, [string]>('select value from settings where name = ?').get(key(login));
	return row ? JSON.parse(row.value) : { current: null, revision: 'new' };
}

/** When this login finished its last review, or null. */
export const reviewedAt = (db: Database, login: string) => state(db, login).current?.at ?? null;

function visibleTrips(db: Database) {
	return db.query<Trip, []>(`select p.trip_id, p.revision, p.summary, p.saved_at,
		p.plan ->> 'title' as title, p.plan ->> 'start' as start, p.plan ->> 'end' as end
		from trip_plans p where p.trip_id not in (select trip_id from trip_deleted)
		and p.revision = (select max(revision) from trip_plans where trip_id = p.trip_id)
		and p.plan ->> 'format' = 1 and not coalesce(p.plan ->> 'sample', 0)
		and not exists (select 1 from trips t, record_owners r where t.id = p.trip_id and r.kind = 'trips' and r.owner = 'vault')`).all();
}

function heads(db: Database, visible: Trip[]) {
	const record = db.query<{ last: number }, []>("select coalesce(max(id), 0) as last from record_changes where kind in ('tasks','goals')").get()!.last;
	const trips = Object.fromEntries(visible.map((t) => [t.trip_id, t.revision]));
	return { record, trips };
}

function changes(db: Database, mark: Mark | null, since: string, visible: Trip[]) {
	const entries: Entry[] = [];
	const records = db.query<Edit, [number, string]>(`select id, kind, record_id, changed_at, before from record_changes
		where kind in ('tasks','goals') and id > ? and changed_at >= ? order by id`).all(mark?.record ?? 0, mark ? '' : since);
	for (const edits of Map.groupBy(records, (r) => r.kind + '/' + r.record_id).values()) {
		const { kind, record_id: id, before } = edits[0]!;
		const prior = before ? JSON.parse(before) : null;
		const row = readShared(db, kind, id);
		if (!row && !prior) continue;
		const was = prior ? JSON.parse(prior.fields) : {};
		const fields = row?.fields ?? {};
		const parts: string[] = [];
		if (!row) parts.push('Deleted');
		else {
			if (!prior) parts.push('Created');
			if (prior && prior.name !== row.name) parts.push('Renamed from ' + prior.name);
			const labels = kind === 'goals' ? { status: 'State', by: 'Year', focus: 'Focus' }
				: { status: 'State', due: 'Due', project: 'Project', minutes: 'Minutes', closed_on: 'Closed' };
			for (const [field, label] of Object.entries(labels)) {
				const from = was[field] ?? (field === 'status' && prior ? 'open' : null);
				const to = fields[field] ?? (field === 'status' ? 'open' : null);
				if (from !== to) parts.push(label + ' ' + (from === null ? '' : from + ' → ') + (to ?? 'cleared'));
			}
			if (was.target_eur !== fields.target_eur) parts.push('Funding target changed');
		}
		entries.push({ kind: kind === 'tasks' ? 'Task' : 'Goal', title: row?.name ?? prior.name,
			href: row ? (kind === 'tasks' ? '/tasks/' : '/life/goals/') + encodeURIComponent(id) : '',
			detail: parts.join(' · ') || 'Edited', at: edits.at(-1)!.changed_at, edits: edits.length,
			done: fields.status === 'done' && was.status !== 'done' });
	}
	const trips = visible.filter((t) => mark ? t.revision > (mark.trips[t.trip_id] ?? 0) : t.saved_at >= since);
	for (const t of trips) entries.push({ kind: 'Trip', title: t.title, href: '/trips/' + encodeURIComponent(t.trip_id),
		detail: [t.summary, [t.start, t.end].filter(Boolean).join(' – ')].filter(Boolean).join(' · '),
		at: t.saved_at, edits: mark ? t.revision - (mark.trips[t.trip_id] ?? 0) : 1, done: false });
	return entries.sort((a, b) => b.at.localeCompare(a.at));
}

export function week(db: Database, login: string, now = Date.now()) {
	return db.transaction(() => {
		const saved = state(db, login);
		const start = addDays(localTime(now, ZONE).date, -6);
		const since = saved.current?.at ?? new Date(moment(start, '00:00', ZONE)).toISOString();
		const visible = visibleTrips(db);
		return { since, first: !saved.current, entries: changes(db, saved.current, since, visible),
			revision: hashOf([saved.revision, heads(db, visible)]), canUndo: saved.previous !== undefined };
	})();
}

const command = checked(object({ revision: filled, undo: flag }));

/** A second device or a new revision between opening and marking must leave unseen changes unread. */
export function markWeek(db: Database, login: string, value: unknown, now = Date.now()) {
	const { revision, undo } = command(value);
	return db.transaction(() => {
		const saved = state(db, login);
		const current = heads(db, visibleTrips(db));
		if (revision !== hashOf([saved.revision, current]) || (undo && saved.previous === undefined))
			throw new RequestError(409, 'Changes arrived. Refresh the review before marking it.');
		const at = new Date(now).toISOString();
		const next = undo ? { current: saved.previous } : { current: { ...current, at }, previous: saved.current };
		db.query('insert into settings values (?, ?, ?) on conflict(name) do update set value = excluded.value, saved_at = excluded.saved_at')
			.run(key(login), JSON.stringify({ ...next, revision: crypto.randomUUID() }), at);
		return week(db, login, now);
	}).immediate();
}
