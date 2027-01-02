import type { Database } from 'bun:sqlite';
import { Places } from '#lib/gear/lists.js';
import { connections, relations, type Relation } from '#lib/explore/relations.js';
import type { ExploreLink, ExploreNode } from '#lib/explore/types.js';
import { fundingTarget } from '../life/funding.js';
import { asText, linkTarget, readItems, type Fields } from '../gear/items.js';
import { graph, nodeId, placeId } from '../map/map.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { finding } from '../overview/copies.js';
import { notePage } from '../overview/notes.js';
import { openProjects } from '../projects/all.js';
import { loadAll } from '../overview/views.js';
import { scanNames } from '../rooms/store.js';
import { splatNames } from '../rooms/splats.js';
import { isStay } from '#lib/trips/model.js';
import { listTrips, readTripsForExplore } from '../trips/service.js';
import { placeOf } from '../trips/vault.js';
import { geography, type TripText } from './geography.js';
import { proposals } from './proposals.js';
import { templateRecords } from './templates.js';
import { decisions } from './changes.js';
import { isLoose } from '#lib/reading.js';
import { readingRows } from '../records/reading.js';
import { actionState } from '../records/actions.js';
import type { RecordKind } from '../records/fields.js';

type Row = { id: string; name: string; fields: string; links: string };
const join = (...parts: string[]) => parts.filter(Boolean).join(' · ');
const url = encodeURIComponent;
export const HOSTS: Record<string, string> = { yes: 'I can stay there', ask: 'Ask to stay there' };
export const VERDICTS: Record<string, string> = { go: 'Go', maybe: 'Maybe', not: 'Not' };
/** The position of a record, or nothing. */
function pointOf(row: Row): { lat?: number; lon?: number } {
	const { lat, lon } = placeOf(row);
	return lat === null || lon === null ? {} : { lat, lon };
}

/**
 * Same technology inventory as /map. Keep the existing detail page as the authority for version findings.
 * Without `every`, only packages with a finding are in it, and the one that `keep` names. There are hundreds of others.
 */
export function technology(snapshots: SnapshotStore, { every = false, keep = '', db }: { every?: boolean; keep?: string; db?: Database } = {}) {
	const sources = loadAll(snapshots, [], ['stack', 'stars', 'decisions']);
	const inventory = graph(sources);
	const verdicts = new Map(sources.stack?.technologies.map((t) => [t.name, t.proposed ? 'To confirm' : t.verdict]));
	// The map keeps one version for each link. A project can have a package in several.
	const versions = new Map<string, Set<string>>();
	for (const p of sources.stars?.packages ?? [])
		for (const { by, version } of p.uses) {
			const key = placeId(by) + '\n' + nodeId('package', p.id);
			versions.set(key, (versions.get(key) ?? new Set()).add(version.trim()));
		}
	const all: ExploreNode[] = inventory.nodes.map((n) => ({ ...n, href: '/map?at=' + url(n.id), status: n.kind === 'technology' ? verdicts.get(n.label) : undefined }));
	const everyLink: ExploreLink[] = inventory.edges.map((e) => {
		const version = [...(versions.get(e.from + '\n' + e.to) ?? [e.version])].filter(Boolean).join(', ');
		return { ...e, version, source: 'Inventory', label: join(relations[e.relation].label, version) };
	});
	// They read the whole inventory, so that a package without a finding is not called unknown.
	const list = snapshots.get('templates');
	const templates = list.state === 'ok' ? templateRecords(list.data, { nodes: all, links: everyLink }, sources.stars?.groups) : { nodes: [], links: [] };
	const about = db ? decisions(db, false).filter((e) => e.relation === 'about') : [];
	const linked = new Set(about.filter((e) => e.active).map((e) => e.from));
	const reading = db ? readingRows(db).filter((r) => r.fields.status !== 'dismissed' && (!isLoose(r.fields) || linked.has('reading:' + r.id))) : [];
	const visible = new Set(reading.map((r) => 'reading:' + r.id));
	const edits = about.filter((e) => visible.has(e.from));
	const confirmed = edits.filter((e) => e.active);
	const attached = new Set(confirmed.map((e) => e.to));
	const nodes = new Map([...all, ...templates.nodes].filter((n) => every || n.kind !== 'package' || n.findings || n.id === keep || attached.has(n.id)).map((n) => [n.id, n]));
	const links = [...everyLink, ...templates.links].filter((l) => nodes.has(l.from) && nodes.has(l.to));
	for (const { id, fields, name } of reading) {
		const key = 'reading:' + id;
		// Never copy query strings, reasons or capture history to the graph.
		const host = new URL(fields.url).hostname;
		nodes.set(key, { id: key, kind: 'reading', label: /^https?:/i.test(name) ? host : name, detail: join(fields.kind, host), href: '/reading?at=' + url(id), status: fields.status });
	}
	for (const { from, to } of confirmed) {
		if (nodes.has(to)) links.push({ from, to, relation: 'about', source: 'Confirmed', label: 'Related tool' });
	}
	// One advisory is one record, however many places it was found in.
	const findingLinks = new Set<string>();
	for (const l of links) findingLinks.add(l.from + '\n' + l.to);
	for (const t of sources.stack?.technologies ?? []) {
		const technology = nodeId('technology', t.name);
		const packages = Map.groupBy((sources.stars?.packages ?? []).filter((p) => p.technology === t.name), (p) => p.name);
		for (const raw of t.findings) {
			const { place, package: name, version, severity, vuln, url: page, urgent } = finding(raw);
			const id = 'finding:' + vuln;
			const known = nodes.get(id);
			nodes.set(id, { id, kind: 'finding', label: vuln, detail: join(severity, name), href: page || known?.href, status: severity, urgent: urgent || known?.urgent });
			const same = packages.get(name) ?? [];
			const to = same.length === 1 ? nodeId('package', same[0]!.id) : '';
			const add = (target: string, relation: 'affects' | 'foundIn') => {
				const key = id + '\n' + target;
				if (nodes.has(target) && !findingLinks.has(key)) {
					findingLinks.add(key);
					links.push({ from: id, to: target, relation, source: 'Inventory', label: join(relations[relation].label, version) });
				}
			};
			add(nodes.has(to) ? to : technology, 'affects');
			add(placeId(place), 'foundIn');
		}
	}
	return {
		schema: 1,
		saved_at: Date.now(),
		nodes: [...nodes.values()],
		links,
		edits: edits.filter((e) => nodes.has(e.to)),
		// Without a list there are no templates, and that is no problem.
		ages: [
			...[sources.freshness('stack'), sources.freshness('stars'), sources.freshness('decisions')].filter((a) => a.state !== 'ok').map(({ label, state }) => ({ label, state })),
			...(list.state === 'unreadable' ? [{ label: 'Templates', state: list.state }] : [])
		]
	};
}

/** Build only the fields needed for navigation. Never pass through note bodies, tickets, contact details or file paths. */
export function life(db: Database, snapshots: SnapshotStore, people = false) {
	const nodes = new Map<string, ExploreNode>();
	const edges: ExploreLink[] = [];
	const edgePairs = new Set<string>();
	const looseByTrip = new Map<string, string[]>();
	const circles = new Map<string, { name: string; label: string; members: Set<string> }>();
	const targets = new Map<string, string>();
	const imported: [string, string][] = [];
	/** Where each person lives, as the record says it. */
	const homes = new Map<string, string>();
	const references: [string, string][] = [];
	function add(kind: string, raw: string, label: string, detail: string, options: Partial<ExploreNode> = {}) {
		const id = kind + ':' + raw;
		nodes.set(id, { id, kind, label, detail, ...options });
		return id;
	}
	function link(from: string, to: string, relation: Relation, label: string, more: Partial<ExploreLink> = {}) {
		edgePairs.add(from + '\n' + to);
		edges.push({ from, to, relation, label, source: 'Record', ...more });
	}
	for (const table of ['places', 'tasks', 'goals', 'pins', 'events', 'applications', 'books', 'recipes', ...(people ? ['people' as const] : [])] satisfies RecordKind[]) {
		const stateOf = actionState(db, table);
		for (const row of db.query<Row, []>(`select id, name, fields, links from ${table} order by name collate nocase`).all()) {
			const f = JSON.parse(row.fields) as Fields;
			const kind = table === 'people' ? 'person' : table.slice(0, -1);
			const href = kind === 'goal' ? '/life/goals/' + url(row.id)
				: kind === 'pin' ? '/life/board?pin=' + url(row.id)
				: ['places', 'tasks', 'events', 'applications', 'books', 'recipes'].includes(table) ? '/' + table + '/' + url(row.id) : undefined;
			const status = asText(kind === 'event' ? f.verdict : kind === 'person' ? f.can_host : f.status);
			const detail =
				kind === 'place'
					? join(asText(f.kind), asText(f.city), asText(f.country))
					: kind === 'recipe'
						? join(asText(f.category), asText(f.servings))
					: kind === 'person'
						? join(asText(f.relation), HOSTS[status] ?? '')
						: kind === 'event'
							? join(VERDICTS[status] ?? 'Not judged', asText(f.day), asText(f.venue), asText(f.city))
						: kind === 'application'
							? join(asText(f.kind), asText(f.provider), status || 'idea', asText(f.deadline))
						: kind === 'book'
							? join(asText(f.author), status || 'want')
						: join(asText(f.area), status);
			const id = add(kind, row.id, row.name, detail, { href, status, state: stateOf?.(f) });
			if (kind === 'event') Object.assign(nodes.get(id)!, { start: asText(f.day) || undefined, end: asText(f.end_day) || undefined }, pointOf(row));
			if (kind === 'person') {
				homes.set(id, linkTarget(f.home_base) || asText(f.home_base));
				Object.assign(nodes.get(id)!, pointOf(row));
			}
			if (kind === 'person') {
				// A shared field describes a circle. It never asserts two people know each other.
				for (const [field, label] of [
					['company', 'Company'],
					['interests', 'Interest'],
					['skills', 'Skill']
				] as const) {
					for (const raw of [f[field]].flat()) {
						const name = asText(raw);
						if (!name) continue;
						const key = field + ':' + name.toLowerCase();
						const circle = circles.get(key) ?? { name, label, members: new Set<string>() };
						circle.members.add(id);
						circles.set(key, circle);
					}
				}
			}
			if (kind === 'place') {
				const city = asText(f.city),
					country = asText(f.country);
				const area = city && add('city', `${country}\0${city}`.toLowerCase(), city, country);
				if (area) link(id, area, 'city', 'In city');
				if (country)
					link(area || id, add('country', country.toLowerCase(), country, 'Saved places'), 'country', 'In country');
				const word = asText(f.kind);
				Object.assign(nodes.get(id)!, pointOf(row), { use: /^home$/i.test(word) ? 'home' : isStay(word) ? 'stay' : undefined });
			}
			if (table === 'people' || table === 'places') {
				targets.set(row.id, id);
				imported.push([id, row.links]);
			}
			if (table === 'places') {
				for (const ref of JSON.parse(row.links) as { id?: string; in: string }[]) {
					if (ref.in !== 'trips' || !ref.id) continue;
					const list = looseByTrip.get(ref.id);
					if (list) list.push(row.id);
					else looseByTrip.set(ref.id, [row.id]);
				}
			}
			if (kind === 'task' && asText(f.project))
				link(id, add('project', asText(f.project), asText(f.project), 'Task project'), 'project', 'Part of');
			if (['task', 'application', 'book'].includes(kind) && f.goal) link(id, 'goal:' + asText(f.goal), 'goal', 'Step towards');
			if (kind === 'goal') {
				if (fundingTarget(f) !== null) {
					const plan = add('funding', 'life', 'Goal funding', 'Compare scenarios', { href: '/finance/investments#funding' });
					link(id, plan, 'funding', relations.funding.label);
				}
				for (const pin of new Set([f.cover, ...(Array.isArray(f.pins) ? f.pins : [])].filter(Boolean)))
					link(id, 'pin:' + asText(pin), 'pin', pin === f.cover ? 'Cover' : 'On board');
				for (const path of Array.isArray(f.links) ? f.links : []) references.push([id, asText(path)]);
			}
		}
	}
	for (const [key, circle] of circles) {
		if (circle.members.size < 2) continue;
		const id = add('circle', key, circle.name, circle.label);
		for (const member of circle.members) link(member, id, 'circle', circle.label);
	}
	const tripText = new Map<string, TripText>();
	const trips = listTrips(db);
	const tripData = readTripsForExplore(db, trips.filter((t) => !t.newer).map((t) => t.id));
	for (const trip of trips) {
		const id = add('trip', trip.id, trip.title, join(trip.sample ? 'Example trip' : '', trip.start ?? '', trip.status), {
			sample: trip.sample,
			href: '/trips/' + url(trip.id),
			start: trip.start ?? undefined,
			end: trip.end ?? undefined,
			status: trip.status,
			picture: trip.picture || undefined
		});
		targets.set(trip.id, id);
		if (trip.newer) continue;
		const { plan, packingItemIds } = tripData.get(trip.id)!;
		const items = plan.days.flatMap(d => d.items.filter(i=>!i.alternative_to));
		tripText.set(id, {
			names:items.flatMap(i=>[i.title,i.location,i.destination]),
			notes:[plan.notes,...plan.days.flatMap(d=>[d.title,d.notes])]
		});
		const scheduledPlaces = new Set<string>();
		let order = 0;
		for (const day of plan.days)
			for (const item of day.items) {
				if (!item.place_id) continue;
				scheduledPlaces.add(item.place_id);
				const date = { day: day.date ?? undefined };
				const place = nodes.get('place:' + item.place_id);
				if (item.kind === 'stay' && place) place.use ??= 'stay';
				if (item.alternative_to) link(id, 'place:' + item.place_id, 'alternative', 'Alternative', date);
				else link(id, 'place:' + item.place_id, 'stop', 'Stop ' + ++order, { ...date, order });
			}
		for (const place of looseByTrip.get(trip.id) ?? [])
			if (!scheduledPlaces.has(place)) link(id, 'place:' + place, 'saved', 'Saved for trip');
		for (const itemId of packingItemIds) link(id, 'gear:' + itemId, 'packing', 'Packing list');
	}
	for (const { id, links } of db
		.query<{ id: string; links: string }, []>(
			'select id, links from trips union all select trip_id as id, links from trip_days'
		)
		.all())
		imported.push(['trip:' + id, links]);
	const items = readItems(db);
	for (const row of db.query<Pick<Row, 'id' | 'name' | 'fields'>, []>('select id, name, fields from outfits order by name collate nocase').all()) {
		const fields = JSON.parse(row.fields) as Fields;
		const outfit = add('outfit', row.id, row.name, asText(fields.occasion), { start: asText(fields.planned) || undefined });
		for (const piece of Array.isArray(fields.pieces) ? fields.pieces : [])
			link(outfit, 'gear:' + asText(piece), 'pieces', relations.pieces.label);
	}
	const locations = new Places(items);
	for (const item of items) {
		const room = locations.room(item);
		const id = add('gear', item.id, item.name, join(item.kind, room), { href: '/gear/' + url(item.id), status: item.status });
		targets.set(item.id, id);
		if (room) link(id, add('room', room.toLowerCase(), room, 'Gear location'), 'room', 'Stored in');
		const holder = locations.holder(item.container);
		if (holder) link(id, 'gear:' + holder.id, 'container', 'Inside');
		const scan = item.scanObject.split('/').slice(0, 2).join('/');
		if (scan) link(id, 'scan:' + scan, 'object', 'Measured in');
	}
	for (const { id, links } of db.query<{ id: string; links: string }, []>('select id, links from items').all())
		imported.push(['gear:' + id, links]);
	const splats = splatNames(db);
	for (const { flat, stamp } of scanNames(db)) {
		const photo = splats.has(flat + '/' + stamp);
		const scan = add('scan', flat + '/' + stamp, flat + ' · ' + stamp, photo ? 'Gaussian splat' : '3D scan', {
			href: '/rooms/' + url(flat) + '/' + url(stamp)
		});
		link(scan, add('flat', flat, flat, 'Room scans'), 'flat', 'Scan of');
	}
	// Resolve links against real routes, including the exact scan and project selected on the goal.
	const notes = snapshots.get('notes');
	/** The address of a note leads to its record too. */
	const moved = new Map<string, string>();
	for (const project of openProjects(db, notes.state === 'ok' ? notes.data.notes : [])) {
		const { name, href, goal, status } = project;
		// A task names its project, so a project without a note has the ID that its tasks give it.
		const key = project.hasNote ? project.id : name;
		const old = notePage(project.id);
		const towards = goal && nodes.has('goal:' + goal);
		if (!towards && !nodes.has('project:' + key) && !references.some(([, path]) => path === href || path === old)) continue;
		const id = add('project', key, name, status, { href });
		moved.set(old, id);
		if (towards) link(id, 'goal:' + goal, 'goal', relations.goal.label);
	}
	const pages = new Map([...moved, ...[...nodes.values()].filter(n => n.href).map((n): [string, string] => [n.href!, n.id])]);
	for (const [from, path] of references) {
		const to = pages.get(path);
		if (to) link(from, to, 'reference', 'Linked record');
	}
	// Imported links establish only a reference. A home base is never a meeting place.
	for (const [from, raw] of imported) {
		for (const ref of JSON.parse(raw) as { id?: string; in: string }[]) {
			const to = ref.id && targets.get(ref.id);
			if (!to || ref.in === 'home_base' || ref.in === 'container' || (ref.in === 'trips' && from.startsWith('place:')))
				continue;
			if (from.startsWith('trip:') && to.startsWith('place:')) {
				if (!edgePairs.has(from + '\n' + to)) link(from,to,'mentions','Place mentioned',{source:'Imported link'});
				continue;
			}
			link(from, to, 'reference', 'Referenced', { source: 'Imported link' });
		}
	}
	const films = snapshots.get('films');
	if (films.state === 'ok')
		for (const film of films.data.films) {
			const id = add('film', film.id, film.title, join(film.month, film.status), { start: film.month, status: film.status });
			for (const { id: area, name, lat, lon, source } of film.locations) {
				const to = add('destination', 'film-area-' + area, name, 'Approximate film location', { lat, lon });
				link(id, to, 'destination', 'Approximate location', {
					source: { event: 'Film event', notes: 'Film notes', landmark: 'Landmark' }[source]
				});
			}
			for (const [relation,cells] of [['footage',film.points],['mapArea',film.maps]] as const) {
				for (const { lat, lon } of cells) {
					if (Math.abs(lat) > 90 || Math.abs(lon) > 180) continue;
					const area = add('footage', lat + ',' + lon, 'Area · ' + lat + ', ' + lon, 'Approximate area', { lat, lon });
					if (relation === 'footage') link(id, area, relation, 'Footage near', { source: 'Rounded camera location' });
					else link(id,area,relation,'Shown on map',{source:'Film plan'});
				}
			}
		}
	geography(nodes,edges,tripText,films.state==='ok'?films.data.destinations:[],homes);
	const edits = decisions(db, people).filter((e) => nodes.has(e.from) && nodes.has(e.to));
	for (const e of edits)
		if (e.active) {
			const definition = connections.find((c) => c.relation === e.relation && c.to === nodes.get(e.to)?.kind);
			if (definition) link(e.from, e.to, definition.relation, definition.label, { source: 'Confirmed' });
		}
	const seen = new Set<string>();
	const links = edges.filter((e) => {
		const key = `${e.from}\0${e.to}\0${e.relation}\0${e.order ?? ''}\0${e.day ?? ''}`;
		if (e.from === e.to || !nodes.has(e.from) || !nodes.has(e.to) || seen.has(key)) return false;
		seen.add(key);
		return true;
	});
	return {
		schema: 1,
		saved_at: Date.now(),
		nodes: [...nodes.values()],
		suggestions: proposals([...nodes.values()],links),
		links,
		edits,
		filmDate: films.state === 'ok' ? films.data.generated : ''
	};
}
