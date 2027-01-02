import type { Database } from 'bun:sqlite';
import { clientOf, clientPage } from '#lib/explore/folders.js';
import { describe, Places, title } from '#lib/gear/lists.js';
import { STATE_NAMES } from '#lib/finance-ideas.js';
import type { Entry } from '#lib/search/match.js';
import { ZONE } from '#lib/overview-time.js';
import { dayInYear, formatRange, localTime } from '#lib/trips/time.js';
import { ideas as investmentIdeas } from './finance/ideas.js';
import { readItems } from './gear/items.js';
import type { Note } from './overview/notes.js';
import { ideas, type OpenTask } from './overview/tasks.js';
import { openProjects } from './projects/all.js';
import { projectRows } from './overview/views.js';
import { canEdit } from './records/edit.js';
import { recordRows, type Listed } from './records/pages.js';
import { readingRows } from './records/reading.js';
import { readAllShared } from './records/store.js';
import { latestSplat } from './rooms/splats.js';
import { currentTrip, listTrips } from './trips/service.js';

/** What the owner can start from the search. Records that the vault still owns get no action to make one. */
function actions(db: Database): Entry[] {
	const current = currentTrip(db, Date.now());
	const trip = current && { title: current.trip.title, href: `/trips/${encodeURIComponent(current.trip.id)}` };
	const room = latestSplat(db);
	const make = (title: string, href: string): Entry => ({ kind: 'action', title, detail: '', href, more: 'create add' });
	return [
		{ kind: 'action', title: 'Explore the travel map', detail: 'Places, trips and films', href: '/explore/map', more: 'geography journeys world' },
		{ kind: 'action', title: 'Technology graph', detail: 'Trace tools and packages', href: '/explore?tools=1', more: 'knowledge graph dependencies versions' },
		...(trip && current.today ? [{ kind: 'action' as const, title: 'Open today’s plan', detail: trip.title, href: `${trip.href}?view=plan`, more: 'trip day now' }] : []),
		...(trip ? [{ kind: 'action' as const, title: 'Pack for the trip', detail: trip.title, href: `${trip.href}?view=packing`, more: 'packing list bags' }] : []),
		...(room ? [{
			kind: 'action' as const,
			title: 'Walk inside the latest scan',
			detail: room.flat,
			href: `/rooms/${encodeURIComponent(room.flat)}/${room.stamp}`,
			more: 'rooms 3D Gaussian splat walkthrough'
		}] : []),
		...(canEdit(db, 'items') ? [make('New item', '/gear#new'), make('New wish', '/gear/wishlist#new')] : []),
		make('New task', '/tasks#new'),
		make('Save a link to Reading', '/reading#new'),
		make('New event', '/events#new'),
		{ ...make('New investment idea', '/finance/investments#new'), more: 'create add finance theme' },
		{ kind: 'action', title: 'Try an investment mix', detail: 'Past falls of a theme beside world shares', href: '/finance/investments#mix-title', more: 'finance crash' },
		make('New application', '/applications#new'),
		make('New book', '/books#new'),
		...(canEdit(db, 'places') ? [make('New place', '/places#new')] : [])
	];
}

/** Pages that the sidebar does not list. */
const PAGES: Entry[] = [
	{ kind: 'page', title: 'Recipes', detail: 'Food', href: '/recipes', more: 'ingredients cooking meals' },
	{ kind: 'page', title: 'Investments', detail: 'Finance', href: '/finance/investments', more: 'portfolio holdings ideas rules shares' },
	{ kind: 'page', title: 'Investment records', detail: 'Finance', href: '/finance/investments/records', more: 'statements funding performance gain' },
	{ kind: 'page', title: 'Taxes', detail: 'Finance', href: '/finance/taxes', more: 'exemption return allowance' }
];

const joined = (...parts: unknown[]) => parts.filter(Boolean).join(' · ');

/** The records that have a plain list and a page. */
const listed = (db: Database, kind: Listed, as: Entry['kind']) =>
	recordRows(db, kind).map(({ id, name, detail }): Entry => ({ kind: as, title: name, detail, href: `/${kind}/${encodeURIComponent(id)}` }));

/** The goals that are not dropped. */
const goals = (db: Database): Entry[] =>
	readAllShared(db, 'goals')
		.filter(({ fields }) => fields.status !== 'dropped')
		.map(({ id, name, fields }) => ({ kind: 'goal', title: name, detail: joined(fields.status === 'done' && 'Done', typeof fields.area === 'string' && title(fields.area), fields.by), href: `/life/goals/${encodeURIComponent(id)}` }));

/** The open tasks, then the ideas. Finished ones stay out, because a task that repeats leaves one behind each time. */
function tasks(db: Database, open: OpenTask[]): Entry[] {
	const today = localTime(Date.now(), ZONE).date;
	return [
		...open.map(({ title, project, due, href }): Entry => ({ kind: 'task', title, detail: joined(project, due && dayInYear(due, today)), href })),
		...ideas(db).map(({ title, project, href }): Entry => ({ kind: 'task', title, detail: joined('Idea', project), href }))
	];
}

type Snapshots = Parameters<typeof projectRows>[0] & { notes?: { notes: Note[] } | null; /** With the tasks of the app. */ tasks?: { tasks: OpenTask[] } | null };
/**
 * Everything that the search finds by its name. People have no entry, but the name of a task can name one (the owner
 * chose this). A trip that cannot be read here is left out, like on Home.
 */
export function searchIndex(db: Database, snapshots: Snapshots): Entry[] {
	const items = readItems(db);
	const places = new Places(items);
	return [
		...actions(db),
		...PAGES,
		...readingRows(db).filter((r) => r.fields.status !== 'dismissed').map(({ id, name, fields }): Entry => ({
			kind: 'reading', title: name, detail: new URL(fields.url).hostname, href: '/reading?at=' + encodeURIComponent(id)
		})),
		...listTrips(db)
			.filter((trip) => !trip.newer)
			.map((trip): Entry => ({ kind: 'trip', title: trip.title, detail: formatRange(trip.start, trip.end), href: `/trips/${encodeURIComponent(trip.id)}` })),
		...goals(db),
		...tasks(db, snapshots.tasks?.tasks ?? []),
		...investmentIdeas(db).map(({ id, name, state, why, against }): Entry => ({ kind: 'idea', title: name, detail: STATE_NAMES[state], more: `${why} ${against}`, href: `/finance/investments#idea-${id}` })),
		...listed(db, 'places', 'place'),
		...listed(db, 'events', 'event'),
		...listed(db, 'applications', 'application'),
		...listed(db, 'books', 'book'),
		...items.map(
			(item): Entry => ({
				kind: 'item',
				title: item.name,
				detail: [item.status === 'owned' ? '' : title(item.status), describe(item) || title(item.kind), places.room(item)].filter(Boolean).join(' · '),
				more: [item.kind, item.brand, item.color, places.shelf(item)].join(' '),
				href: `/gear/${encodeURIComponent(item.id)}`
			})
		),
		...openProjects(db, snapshots.notes?.notes ?? []).map(({ name, summary, href }): Entry => ({ kind: 'project', title: name, detail: '', more: summary, href })),
		...projectRows(snapshots).map(({ name }): Entry => ({ kind: 'project', title: name, detail: '', href: `/projects/${name}` })),
		...[...new Set(projectRows(snapshots).map(({ name }) => clientOf(name, snapshots.stars?.groups)).filter((c): c is string => Boolean(c)))]
			.sort((a, b) => a.localeCompare(b, 'en'))
			.map((client): Entry => ({ kind: 'project', title: client, detail: 'Client', more: 'client work projects', href: clientPage(client) }))
	];
}
