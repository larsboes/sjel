import type { Database } from 'bun:sqlite';
import { clientOf, clientPage } from '#lib/explore/folders.js';
import { describe, Places, title } from '#lib/gear/lists.js';
import type { Entry } from '#lib/search/match.js';
import { formatRange } from '#lib/trips/time.js';
import { readItems } from './gear/items.js';
import type { Note } from './overview/notes.js';
import { openProjects } from './projects/all.js';
import { projectRows } from './overview/views.js';
import { canEdit } from './records/edit.js';
import { recordRows } from './records/pages.js';
import { readingRows } from './records/reading.js';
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
		...(canEdit(db, 'places') ? [make('New place', '/places#new')] : [])
	];
}

/**
 * Everything that the search finds by its name. People are not in it: the owner has not decided that yet. A trip that
 * cannot be read here is left out, like on Home.
 */
export function searchIndex(db: Database, snapshots: Parameters<typeof projectRows>[0] & { notes?: { notes: Note[] } | null }): Entry[] {
	const items = readItems(db);
	const places = new Places(items);
	return [
		...actions(db),
		...readingRows(db).filter((r) => r.fields.status !== 'dismissed').map(({ id, name, fields }): Entry => ({
			kind: 'reading', title: name, detail: new URL(fields.url).hostname, href: '/reading?at=' + encodeURIComponent(id)
		})),
		...listTrips(db)
			.filter((trip) => !trip.newer)
			.map((trip): Entry => ({ kind: 'trip', title: trip.title, detail: formatRange(trip.start, trip.end), href: `/trips/${encodeURIComponent(trip.id)}` })),
		...recordRows(db, 'places').map(({ id, name, detail }): Entry => ({ kind: 'place', title: name, detail, href: `/places/${encodeURIComponent(id)}` })),
		...recordRows(db, 'events').map(({ id, name, detail }): Entry => ({ kind: 'event', title: name, detail, href: `/events/${encodeURIComponent(id)}` })),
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
