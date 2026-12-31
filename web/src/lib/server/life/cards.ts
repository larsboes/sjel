/**
 * The weekly review as cards, one question each. They are built on request from what the server already holds, so there
 * is no copy that can be older than its records. A card without content is left out. A source that cannot be read, or is
 * old, shows on its card and on the card of the system, so it never looks like nothing to do.
 */
import type { Database } from 'bun:sqlite';
import { parseTime, ZONE } from '#lib/overview-time.js';
import { conflictsOf, nightsWithoutStay, phaseOf } from '#lib/trips/insights.js';
import { addDays, daysBetween, localTime, shortDay } from '#lib/trips/time.js';
import { counted, someOf } from '#lib/ui/text.js';
import { REPORT_AGE } from '../../../routes/api/today/today.js';
import { answerTo } from '../answers/answers.js';
import { asText, webAddress } from '../gear/items.js';
import { backupDays } from '../overview/backups.js';
import { health } from '../overview/health.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { loadAll, security, type Freshness } from '../overview/views.js';
import { openProjects } from '../projects/all.js';
import { readAllShared } from '../records/store.js';
import { listTrips, readTrip } from '../trips/service.js';
import { commitments, type Commitments } from './commitments.js';
import { goalsOf, pinsOf, unanswered, yearsAt } from './views.js';
import { week } from './week.js';

/** A trip shows this many days before it starts. */
const TRIP_AHEAD = 42;
/** An event without an answer shows this many days before it. The same as in `WeekReview` of the apps. */
const EVENT_AHEAD = 28;
/** A review looks at the backups of these days. */
const BACKUP_DAYS = 7;
const DAY = 86_400_000;
/** The clocks of the node and of a file can differ this much. */
const CLOCKS = 60_000;

/** `at` is when the source was measured, or read for a record of the app. Null when nobody knows. */
export type Source = { label: string; href: string; state: Freshness['state']; at: number | null };
type Matter = { title: string; detail: string; href: string };

const PAGES = { tasks: '/tasks', notes: '/projects', stack: '/projects', decisions: '/security', nightly: '/#nightly' } as const;

const idOf = (stored: { id: string; revision: string } | null) => stored && { id: stored.id, revision: stored.revision };

/** The events that wait for a yes or a no, the next one first. One without a day comes last. */
function openEvents(db: Database, today: string) {
	const through = addDays(today, EVENT_AHEAD);
	return readAllShared(db, 'events').map(({ id, revision, name, fields }) => {
		const text = (field: string) => asText(fields[field]);
		return {
			name, href: '/events/' + encodeURIComponent(id), record: { id, revision }, maybe: text('verdict') === 'maybe', answered: ['go', 'not'].includes(text('verdict')),
			day: text('day'), until: text('end_day') || text('day'), time: text('time'), place: [text('venue'), text('city')].filter(Boolean).join(', '), price: text('price'), page: webAddress(text('url'))
		};
	}).filter(({ answered, day, until }) => !answered && (!day || (until >= today && day <= through)))
		.sort((a, b) => (a.day || '9999').localeCompare(b.day || '9999') || a.time.localeCompare(b.time) || a.name.localeCompare(b.name, 'en'));
}

/** The one that changed last comes first, because the older ones had their turn. */
function openIdeas(db: Database) {
	const changed = new Map(db.query<{ id: string; imported_at: string }, []>('select id, imported_at from tasks').all().map((row) => [row.id, row.imported_at]));
	return readAllShared(db, 'tasks').filter(({ fields }) => fields.status === 'idea').map(({ id, revision, name, fields }) => ({
		name, href: '/tasks/' + encodeURIComponent(id), record: { id, revision }, project: asText(fields.project), summary: asText(fields.summary)
	})).sort((a, b) => changed.get(b.record.id)!.localeCompare(changed.get(a.record.id)!) || a.name.localeCompare(b.name, 'en'));
}

function tripsAhead(db: Database, now: number) {
	const all = listTrips(db).filter(({ sample, status }) => !sample && status !== 'cancelled');
	const near = all.filter((trip) => {
		const { state } = phaseOf(trip, now);
		return state === 'running' || (state === 'upcoming' && daysBetween(localTime(now, trip.timezone).date, trip.start!) <= TRIP_AHEAD);
	}).sort((a, b) => a.start!.localeCompare(b.start!));
	return {
		newer: all.filter(({ newer }) => newer).length,
		trips: near.map(({ id, title, start, end, timezone, picture }) => {
			const { plan, packing } = readTrip(db, id);
			const phase = phaseOf({ start, end, timezone }, now);
			// On the way, only what is still to come counts.
			const today = localTime(now, timezone).date;
			const ahead = ({ date }: { date: string | null }) => !date || date >= today;
			const days = plan.days.filter(ahead);
			const nights = nightsWithoutStay(plan).filter(ahead).length;
			const clashes = days.filter((day) => conflictsOf(plan, day).length).length;
			const booked = days.flatMap(({ items }) => items).filter(({ kind, alternative_to }) => alternative_to === null && (kind === 'stay' || kind === 'transport'));
			const unsure = booked.filter(({ state }) => state !== 'confirmed').length;
			const packed = packing.filter((line) => line.packed).length;
			return {
				id, title, start: start!, end: end!, picture, href: '/trips/' + encodeURIComponent(id),
				phase: phase.text,
				open: [
					!plan.days.some(({ items }) => items.length) && 'Nothing planned yet',
					nights && `${counted(nights, 'night')} without a stay`,
					unsure && `${counted(unsure, 'booking')} not confirmed`,
					clashes && `Times clash on ${counted(clashes, 'day')}`,
					phase.state === 'upcoming' && packed < packing.length && !plan.custom.hidden.includes('packing') && `${packed} of ${packing.length} packed`
				].filter((text) => typeof text === 'string')
			};
		})
	};
}

/** Days after the last look at the backups count as unknown there, so an old copy must say so itself. */
function backupTimes(snapshots: SnapshotStore, now: number): Source {
	const backups = snapshots.get('backups');
	const at = backups.state === 'ok' ? parseTime(backups.data.generated) : null;
	return { label: 'Backup times', href: '/', state: backups.state !== 'ok' ? backups.state : at === null || now - at > 2 * DAY ? 'old' : 'ok', at };
}

/** What failed, is late or cannot be seen on the machines. The same limits as on Home. */
function systemMatters(db: Database, snapshots: SnapshotStore, all: ReturnType<typeof loadAll>, now: number) {
	const matters: Matter[] = [];
	const nightly = all.nightly;
	if (nightly?.failed.length) matters.push({ title: 'Nightly checks failed', detail: `${someOf(nightly.failed)} · ${all.freshness('nightly').age}`, href: '/#nightly' });
	const node = health();
	const from = addDays(localTime(now, ZONE).date, 1 - BACKUP_DAYS);
	const backups = snapshots.get('backups');
	if (backups.state === 'ok')
		for (const { name, missed } of backupDays(backups.data.backups, now, [{ name: 'Web app', stamp: node?.backups[0]?.stamp ?? null }])) {
			const recent = missed.filter((date) => date >= from);
			if (recent.length) matters.push({ title: `${name}: no backup on ${counted(recent.length, 'day')}`, detail: recent.map(shortDay).join(', '), href: '/' });
		}
	for (const { label, stamp, days } of node?.backups ?? []) {
		if (stamp === null || stamp > now + CLOCKS) matters.push({ title: `${label}: unknown`, detail: 'The node has no time of the last one.', href: '/' });
		else if (now - stamp > days * DAY) matters.push({ title: `${label} is late`, detail: `Last one ${counted(Math.floor((now - stamp) / DAY), 'day')} ago`, href: '/' });
	}
	if (node) {
		const { report } = node;
		if (!report || report.at > now + CLOCKS || now - report.at > REPORT_AGE) matters.push({ title: `Service status ${report ? 'out of date' : 'unavailable'}`, detail: 'The state of the services is not known.', href: '/' });
		else {
			const down = report.services.filter(({ state }) => state !== 'active').map(({ name }) => name);
			if (down.length) matters.push({ title: `${counted(down.length, 'service')} not active`, detail: someOf(down), href: '/' });
			if (report.failures) matters.push({ title: counted(report.failures, 'failed unit'), detail: '', href: '/' });
		}
	}
	const found = all.decisions && security(all.decisions);
	if (found) {
		const answered = answerTo(db);
		const open = found.items.filter((item) => { const answer = answered(item); return !answer || answer.problem !== null; });
		if (open.length) matters.push({ title: `${counted(open.length, 'security decision')} ${open.length === 1 ? 'waits' : 'wait'}`, detail: someOf(open.map(({ title }) => title), 2), href: '/security' });
		if (found.fixes.length) matters.push({ title: `${counted(found.fixes.length, 'security update')} ${found.fixes.length === 1 ? 'needs' : 'need'} you`, detail: someOf(found.fixes.map((fix) => fix.package)), href: '/security' });
		if (found.gap) matters.push({ title: 'The security scan has gaps', detail: found.gap, href: '/security' });
	}
	return { matters, reportAt: node?.report?.at ?? null, node: !!node };
}

/** `review` and `plan` are the parts that the cards come from. `plan` is null when the goals and tasks cannot be read. */
export function review(db: Database, snapshots: SnapshotStore, login: string, now = Date.now()) {
	const lost: Matter[] = [];
	/** One broken record never stops the other cards. The log has no content of it. */
	function read<T>(name: string, href: string, build: () => T): T | null {
		try {
			return build();
		} catch {
			console.error(`Cannot read this for the weekly review: ${name}.`);
			lost.push({ title: `${name}: not readable`, detail: 'Its cards can be missing or incomplete.', href });
			return null;
		}
	}
	const own = (label: string, href: string): Source => ({ label, href, state: 'ok', at: now });
	const all = loadAll(snapshots);
	const from = (name: keyof typeof PAGES): Source => {
		const { label, state, at } = all.freshness(name);
		return { label, href: PAGES[name], state, at };
	};
	const today = localTime(now, ZONE).date;
	const seen = week(db, login, now);
	const plan = read('Goals and tasks', '/tasks', () => commitments(db, snapshots, now));
	const projects = read('Projects', '/projects', () => openProjects(db, all.notes?.notes ?? []).map((project) => ({
		name: project.name, href: project.href, status: project.status, next: project.next, due: project.due, goal: project.goal, priority: project.priority, record: idOf(project.stored)
	})).sort((a, b) => (a.priority ?? 9) - (b.priority ?? 9) || a.name.localeCompare(b.name, 'en'))) ?? [];
	const taskSources = [own('Tasks', '/tasks'), from('tasks')];
	const projectSources = [own('Projects', '/projects'), from('notes')];

	const finished = seen.entries.filter(({ done }) => done);
	const dated = (keep: (due: string) => boolean) => projects.filter(({ due }) => due && keep(due));
	const deadlines = plan?.deadlines ?? [];
	const through = addDays(today, 6);
	const late = { tasks: deadlines.filter(({ due }) => due && due < today), projects: dated((due) => due < today) };
	const next = { tasks: deadlines.filter(({ due }) => due && due >= today && due <= through), projects: dated((due) => due >= today && due <= through), later: deadlines.filter(({ due }) => !due || due > through) };

	const goals = read('Goals', '/life', () => {
		const every = goalsOf(db, pinsOf(db));
		return {
			focus: every.filter(({ status, focus }) => status === 'open' && focus).map(({ id, name, picture, steps }) => {
				const step = steps[0] && !steps[0].done ? steps[0] : null;
				const project = step ? undefined : projects.find((one) => one.goal === id && one.status === 'active' && one.next);
				return { id, name, picture, href: '/life/goals/' + encodeURIComponent(id), step, project: project ? { name: project.name, href: project.href, next: project.next } : null };
			}),
			waiting: unanswered(every, yearsAt(now)).length
		};
	});
	const attention = plan?.attention.filter(({ deadline }) => deadline) ?? [];
	const stuck = projects.filter(({ status, next }) => status === 'active' && !next);
	const ahead = read('Trips', '/trips', () => tripsAhead(db, now));
	if (ahead?.newer) lost.push({ title: `${counted(ahead.newer, 'trip')} from a newer release`, detail: 'This version of the app cannot open it.', href: '/trips' });
	const events = read('Events', '/events', () => openEvents(db, today)) ?? [];
	const ideas = read('Ideas', '/tasks', () => openIdeas(db)) ?? [];
	const system = read('Machines', '/', () => systemMatters(db, snapshots, all, now));
	const backups = backupTimes(snapshots, now);
	const unread = [...(Object.keys(PAGES) as (keyof typeof PAGES)[]).map(from), backups].filter(({ state }) => state !== 'ok');
	const affected = plan?.affected ?? [];

	const cards = [
		finished.length > 0 && { id: 'done' as const, sources: [own('Changes of goals and tasks', '/tasks')], since: seen.since, finished },
		late.tasks.length + late.projects.length > 0 && { id: 'late' as const, sources: [...taskSources, ...projectSources], ...late },
		next.tasks.length + next.projects.length + next.later.length > 0 && {
			id: 'week' as const, sources: [...taskSources, ...projectSources], today, through, ...next,
			// Overdue work needs time in the next days too.
			load: deadlines.filter(({ due }) => due && due <= through).map(({ due, minutes }) => ({ due, minutes })), filmDate: plan?.filmDate ?? null
		},
		!!goals && (goals.focus.length > 0 || goals.waiting > 0 || attention.length > 0 || plan?.funding?.gap != null) && {
			id: 'goals' as const, sources: [own('Goals', '/life'), ...(plan?.funding ? [{ ...own('Saved funding plan', '/finance/investments#funding'), at: Date.parse(plan.funding.saved) }] : [])],
			...goals, attention, funding: plan?.funding ?? null
		},
		stuck.length > 0 && { id: 'projects' as const, sources: projectSources, stuck },
		ideas.length > 0 && { id: 'ideas' as const, sources: [own('Tasks', '/tasks')], ideas },
		events.length > 0 && { id: 'events' as const, sources: [own('Events', '/events')], events },
		!!ahead?.trips.length && { id: 'trips' as const, sources: [own('Trips', '/trips')], trips: ahead.trips },
		(!!system?.matters.length || lost.length > 0 || unread.length > 0 || affected.length > 0) && {
			id: 'system' as const,
			// The other ones stand on the card itself.
			sources: [...(system?.node ? [{ label: 'Node status', href: '/', state: system.reportAt === null ? 'missing' as const : 'ok' as const, at: system.reportAt }] : []), backups, from('nightly'), from('decisions'), from('stack')].filter(({ state }) => state === 'ok'),
			matters: [...lost, ...(system?.matters ?? [])], unread, affected
		},
		{ id: 'seen' as const, sources: [own('Changes of goals, tasks and trip plans', '/tasks')], first: seen.first, since: seen.since, entries: seen.entries }
	].filter((card) => card !== false);
	return { made: now, cards, review: seen, plan };
}
export type Review = ReturnType<typeof review>;
export type Card = Review['cards'][number];
export type CardOf<Id extends Card['id']> = Extract<Card, { id: Id }>;
export type Deadline = Commitments['deadlines'][number];
