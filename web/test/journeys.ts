import type { Database } from 'bun:sqlite';
import { createRecord } from '../src/lib/server/records/edit.js';
import { changeTrip, createTrip, readTrip } from '../src/lib/server/trips/service.js';
import { blankItem, type Operation } from '../src/lib/trips/model.js';
import { addDays } from '../src/lib/trips/time.js';

/** Invented trips, places, films and hosts all over Europe, for the map. No name exists, and the positions are only spread out. */
const PLACES: [name: string, kind: string, city: string, country: string, lat: number, lon: number][] = [
	['Lamp House', 'home', 'Mossford', 'Fernland', 57.48, -4.22],
	['Slate Hostel', 'hostel', 'Mossford', 'Fernland', 57.41, -5.47],
	['Heron Jetty', 'sight', 'Mossford', 'Fernland', 57.27, -5.74],
	['Peat Smokehouse', 'food', 'Mossford', 'Fernland', 57.69, -5.69],
	['Glasswater Hut', 'hut', 'Nordvik', 'Skerria', 61.63, 7.98],
	['Seven Falls', 'walk', 'Nordvik', 'Skerria', 62.12, 7.09],
	['Copper Sauna', 'swim', 'Nordvik', 'Skerria', 60.86, 7.11],
	['Pier Nine', 'food', 'Nordvik', 'Skerria', 60.4, 5.31],
	['Larch Pass', 'walk', 'Tarnheim', 'Altamark', 46.43, 13.74],
	['Blue Tarn', 'swim', 'Tarnheim', 'Altamark', 46.36, 13.87],
	['Beekeeper’s Loft', 'guesthouse', 'Tarnheim', 'Altamark', 46.29, 13.94],
	['Salt Library', 'sight', 'Tarnheim', 'Altamark', 45.65, 13.78],
	['Fig Terrace', 'apartment', 'Kalypso', 'Thalia', 35.34, 25.13],
	['White Gorge', 'walk', 'Kalypso', 'Thalia', 35.27, 23.96],
	['Octopus Table', 'food', 'Kalypso', 'Thalia', 35.52, 24.02],
	['Ash Crater', 'walk', 'Vulcanta', 'Thalia', 37.75, 14.99],
	['Citrus Yard', 'food', 'Vulcanta', 'Thalia', 37.07, 15.29],
	['Basalt Beach', 'sight', 'Steinvik', 'Skerria', 63.4, -19.04],
	['Warm River', 'swim', 'Steinvik', 'Skerria', 64.02, -21.21],
	['Amber Market', 'shop', 'Lindemaa', 'Balta', 59.44, 24.75],
	['Bog Boardwalk', 'walk', 'Lindemaa', 'Balta', 59.47, 25.64],
	['Granite Lighthouse', 'sight', 'Pen Vor', 'Armora', 48.68, -3.88],
	['Cider Barn', 'food', 'Pen Vor', 'Armora', 48.45, -4.42]
];
const TRIPS: [title: string, days: number, length: number, stops: string[]][] = [
	['Fjords by train', -540, 7, ['Pier Nine', 'Copper Sauna', 'Glasswater Hut', 'Seven Falls']],
	['Huts and tarns', -470, 6, ['Salt Library', 'Beekeeper’s Loft', 'Blue Tarn', 'Larch Pass']],
	['Northern light, slowly', -330, 5, ['Heron Jetty', 'Slate Hostel', 'Peat Smokehouse']],
	['Island winter', -290, 8, ['Fig Terrace', 'Octopus Table', 'White Gorge']],
	['Volcano week', -150, 5, ['Citrus Yard', 'Ash Crater']],
	['Rivers of steam', 95, 6, ['Warm River', 'Basalt Beach']],
	['Bogs and amber', 170, 4, ['Amber Market', 'Bog Boardwalk']]
];
const HOSTS: [name: string, can: string, lat: number, lon: number][] = [
	['Cleo Placeholder', 'yes', 47.27, 11.39], ['Dov Invented', 'yes', 55.68, 12.57], ['Edda Nobody', 'ask', 50.06, 19.94], ['Finn Fiction', 'ask', 43.3, 5.37]
];
const EVENTS: [name: string, verdict: string, inDays: number, lat: number, lon: number][] = [
	['Tidal choir', 'go', 40, 48.39, -4.49], ['Night of small films', 'maybe', 62, 45.44, 12.33], ['Accordion ferry', '', 75, 60.17, 24.94]
];

const idOf = (kind: number, n: number) => `${String(kind).repeat(8)}-0000-4000-8000-${String(100 + n).padStart(12, '0')}`;
export function addJourneys(db: Database, today: string): { id: string; title: string; month: string; status: string; points: object[]; maps: object[] }[] {
	const ids = new Map<string, string>();
	for (const [n, [name, kind, city, country, lat, lon]] of PLACES.entries()) {
		ids.set(name, idOf(1, n));
		createRecord(db, 'places', 'demo', { id: idOf(1, n), name, values: { kind, city, country, coordinates: `${lat}, ${lon}` }, text: '' });
	}
	for (const [n, [name, can_host, lat, lon]] of HOSTS.entries())
		createRecord(db, 'people', 'demo', { id: idOf(2, n), name, values: { relation: 'Friend', can_host, coordinates: `${lat}, ${lon}` }, text: '' });
	for (const [n, [name, verdict, inDays, lat, lon]] of EVENTS.entries())
		createRecord(db, 'events', 'demo', { id: idOf(3, n), name, values: { ...(verdict ? { verdict } : {}), day: addDays(today, inDays), coordinates: `${lat}, ${lon}` }, text: '' });
	for (const [title, days, length, stops] of TRIPS) {
		const start = addDays(today, days);
		const id = createTrip(db, { title, start, end: addDays(start, length), timezone: 'Europe/Berlin', currency: 'EUR' });
		const { plan } = readTrip(db, id);
		const operations: Operation[] = stops.map((name, n) => {
			const kind = PLACES.find(([place]) => place === name)![1];
			const sleeps = ['hostel', 'hut', 'guesthouse', 'apartment'].includes(kind);
			return { type: 'add_item', day_id: plan.days[n]!.id, item: blankItem(`stop-${n}`, plan, { place_id: ids.get(name), time: '10:00', ...(sleeps ? { kind: 'stay' as const, end_days: 1 } : {}) }) };
		});
		changeTrip(db, id, { base_revision: 1, summary: 'Demo', operations });
		if (days < 0) db.query("insert into explore_changes (source,target,relation,active,changed_at,login) values (?,?,'visit',1,?,'demo')").run('trip:' + id, 'place:' + ids.get(stops.at(-1)!), today);
	}
	const month = (days: number) => addDays(today, days).slice(0, 7);
	return [
		{ id: 'fjord', title: 'Water, falling', month: month(-538), status: 'Delivered', points: [{ lat: 62.1, lon: 7.1 }, { lat: 61.2, lon: 6.5 }], maps: [] },
		{ id: 'winter', title: 'Island winter', month: month(-288), status: 'Project', points: [], maps: [{ lat: 35.4, lon: 24.5 }] },
		{ id: 'delta', title: 'Birds of the delta', month: month(-700), status: 'Project', points: [{ lat: 45.1, lon: 29.5 }], maps: [] }
	];
}
