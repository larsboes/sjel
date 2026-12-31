import type { Database } from 'bun:sqlite';
import { isPackable, Places } from '#lib/gear/lists.js';
import type { Plan, TripView } from '#lib/trips/model.js';
import { decisions } from '../explore/changes.js';
import { asText, readItems, type GearItem } from '../gear/items.js';
import { hashOf } from '../records/import.js';
import { readAllShared, readShared } from '../records/store.js';

const isHidden = (plan: Plan) => plan.custom.hidden.includes('packing');
const whereIs = (places: Places, item: GearItem) => [places.room(item), places.shelf(item)].filter(Boolean).join(' · ');

/** Where each item of the packing list is stored, by its ID. The trip page gets it, and the offline copy does not. */
export function storedAt(db: Database, { plan, packing }: Pick<TripView, 'plan' | 'packing'>): Record<string, string> {
	const listed = new Set(isHidden(plan) ? [] : packing.map((line) => line.item_id));
	if (!listed.size) return {};
	const items = readItems(db), places = new Places(items);
	return Object.fromEntries(items.filter((item) => listed.has(item.id)).map((item) => [item.id, whereIs(places, item)]));
}

/** Only send pieces of outfits planned on a trip day. Date overlap is a suggestion. */
export function outfitPreview(db: Database, plan: Plan) {
	const dates = new Set(plan.days.map((d) => d.date).filter(Boolean));
	const outfits = plan.sample || isHidden(plan) || !dates.size ? []
		: readAllShared(db, 'outfits').filter((o) => dates.has(asText(o.fields.planned)));
	const items = outfits.length ? readItems(db) : [];
	const places = new Places(items);
	const gear = new Map(items.map((item) => [item.id, item]));
	const sets = outfits.map(({ id, name, fields }) => {
		const pieces = Array.isArray(fields.pieces) ? fields.pieces : [];
		return { id, name, day: asText(fields.planned), pieces: pieces.map((key) => {
			const item = gear.get(asText(key));
			return item ? { id: item.id, name: item.name, available: isPackable(item),
				location: whereIs(places, item) }
				: { id: asText(key), name: 'Unknown piece', available: false, location: '' };
		}) };
	});
	return { sets, revision: hashOf(sets) };
}

export function preparation(db: Database, id: string, plan: Plan) {
	const links = plan.sample ? [] : decisions(db, false).filter((d) => d.active);
	const events = links.filter((d) => d.to === 'trip:' + id && d.relation === 'considered').flatMap(({ from }) => {
		const event = readShared(db, 'events', from.slice('event:'.length));
		if (!event) return [];
		const venues = links.filter((d) => d.from === from && d.relation === 'venue').flatMap(({ to }) => {
			const place = readShared(db, 'places', to.slice('place:'.length));
			return place ? [{ name: place.name, href: '/places/' + encodeURIComponent(place.id) }] : [];
		});
		const f = event.fields;
		return [{ id: event.id, title: event.name, day: asText(f.day), end: asText(f.end_day), time: asText(f.time),
			verdict: asText(f.verdict), venue: asText(f.venue), venues }];
	});
	return { events: events.sort((a, b) => a.day.localeCompare(b.day)), outfits: outfitPreview(db, plan),
		dates: plan.days.map((d) => d.date) };
}

export type Preparation = ReturnType<typeof preparation>;
