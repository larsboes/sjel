/**
 * What the parts of a trip say together. Each part keeps its own rules and its own page: this only picks what is open, what is
 * still to pack and what is booked, and names where to change it. A part that the owner has hidden says nothing.
 */
import { mainItems } from './apply.js';
import { partsOf, shortlistKinds } from './custom.js';
import { conflictsOf, costsOf, nightsWithoutStay, phaseOf, type Costs } from './insights.js';
import { nameOf, type Day, type Item, type Plan, type TripView } from './model.js';
import { hostOf, isPlanned } from './options.js';
import { sourceLink } from './ticket.js';
import { addDays, localTime, shortDay } from './time.js';
import { counted } from '../ui/text.js';
import type { Preparation } from '../server/trips/preparation.js';

/** Where an open thing changes: a day, an item, or the Ideas tab with one kind of the shortlist. */
export type Lead = { text: string; day?: string; item?: string; ideas?: string };
export type Open = { id: 'nights' | 'clashes' | 'bookings' | 'choices' | 'questions'; /** For one line. */ short: string; label: string; leads: Lead[] };
export type ToPack = { total: number; left: number; /** What is left, by the place where it is stored. The last one can have no place. */ groups: { place: string; names: string[] }[] };
export type Booking = { id: string; name: string; when: string; code: string; papers: { title: string; url: string; file: string }[] };
export type Overview = {
	/** Empty when the trip is over. */
	open: Open[];
	/** Null when nothing is on the list, when the owner has hidden it and when the trip is over. */
	packing: ToPack | null;
	places: { planned: number; mapped: boolean; saved: Spot[]; /** Not on the map. */ unplaced: Spot[] } | null;
	costs: Costs | null;
	bookings: Booking[];
};
type Spot = { id: string; name: string };
type View = Pick<TripView, 'plan' | 'places' | 'loose' | 'packing' | 'gear'>;

const CLOSED = ['done', 'cancelled'];
const isBooked = (item: Item) => item.state === 'confirmed' || !!item.booking.trim();

/** `stored` says where each item of the packing list is kept. The offline copy does not have it. */
export function overviewOf(view: View, now: number, stored: Record<string, string> = {}): Overview {
	const { plan, places } = view;
	const shown = new Set(partsOf(plan.custom).filter((p) => !p.hidden).map((p) => p.id));
	const today = localTime(now, plan.timezone).date;
	const over = phaseOf(plan, now).state === 'past' || CLOSED.includes(plan.status);
	/** A day, or a stay that began before it, still counts today. */
	const isAhead = (day: Day, item?: Item) => !day.date || addDays(day.date, item?.end_days ?? 0) >= today;
	const dayName = (day: Day) => (day.date ? shortDay(day.date) : day.title || `Day ${plan.days.indexOf(day) + 1}`);
	const all = plan.days.flatMap((day) => mainItems(day).map((item) => ({ day, item })));
	const costs = costsOf(plan);

	return {
		open: over ? [] : openOf(),
		packing: !over && shown.has('packing') && view.packing.length ? packingOf(view, stored) : null,
		places: placesOf(),
		costs: shown.has('costs') && costs.totals.length ? costs : null,
		bookings: all.filter(({ day, item }) => isBooked(item) && (over || isAhead(day, item))).map(({ day, item }) => ({
			id: item.id, name: nameOf(item, places), when: dayName(day), code: item.booking.trim(), papers: papersOf(plan, item)
		}))
	};

	function openOf(): Open[] {
		const days = plan.days.filter((day) => isAhead(day));
		const dayLeads = (some: Day[]) => some.map((day) => ({ text: dayName(day), day: day.id }));
		const nights = nightsWithoutStay(plan).filter((day) => isAhead(day));
		const clashes = days.filter((day) => conflictsOf(plan, day).length);
		const loose = all.filter(({ day, item }) => (item.kind === 'transport' || item.kind === 'stay') && !isBooked(item) && isAhead(day, item));
		// Once one of a kind is in the plan, the others are only what was looked at.
		const choices = !shown.has('ideas') ? [] : shortlistKinds(plan).flatMap(({ id, label, options }) => {
			const live = options.filter((o) => o.status !== 'out');
			const decided = live.some((o) => isPlanned(plan, o) || (o.kind === 'route' && o.status === 'favourite'));
			return live.length && !decided ? [{ text: `${label} (${live.length})`, ideas: id }] : [];
		});
		const questions = shown.has('ideas') ? plan.questions.filter((q) => !q.answer.trim()) : [];
		const lines: Open[] = [
			{ id: 'nights', short: `${counted(nights.length, 'night')} without a stay`, label: 'No stay', leads: dayLeads(nights) },
			{ id: 'clashes', short: `times do not fit on ${counted(clashes.length, 'day')}`, label: 'Times do not fit', leads: dayLeads(clashes) },
			{ id: 'bookings', short: `${loose.length} without a booking`, label: 'No booking', leads: loose.map(({ item }) => ({ text: nameOf(item, places), item: item.id })) },
			{ id: 'choices', short: `${counted(choices.length, 'choice')} to make`, label: 'To choose', leads: choices },
			{ id: 'questions', short: counted(questions.length, 'open question'), label: 'Questions', leads: questions.map((q) => ({ text: q.text, ideas: '' })) }
		];
		return lines.filter((line) => line.leads.length);
	}

	function placesOf(): Overview['places'] {
		const planned = [...new Set(all.flatMap(({ item }) => item.place_id ?? []))];
		const known = [...new Set([...planned, ...view.loose])].flatMap((id) => places[id] ?? []);
		if (!known.length) return null;
		const mapped = known.filter((p) => p.lat !== null && p.lon !== null);
		return { planned: planned.length, mapped: mapped.length > 0, saved: view.loose.flatMap((id) => places[id] ?? []), unplaced: known.filter((p) => !mapped.includes(p)) };
	}
}

export const isEmpty = ({ open, packing, places, costs, bookings }: Overview) => !open.length && !packing && !places && !costs && !bookings.length;

/** The outfits of the trip days and their pieces that are not on the packing list. After a change of the dates the page has to load them again. */
export function outfitsOf(prep: Preparation, { plan: { days }, packing }: Pick<TripView, 'plan' | 'packing'>) {
	const changed = days.length !== prep.dates.length || days.some((d, i) => d.date !== prep.dates[i]);
	const listed = new Set(packing.map((p) => p.item_id));
	const sets = changed ? [] : prep.outfits.sets;
	const pieces = [...new Map(sets.flatMap((s) => s.pieces).map((p) => [p.id, p])).values()];
	return { changed, listed, sets, pieces, missing: pieces.filter((p) => p.available && !listed.has(p.id)) };
}

function packingOf({ packing, gear }: View, stored: Record<string, string>): ToPack {
	const left = packing.filter((line) => !line.packed);
	const groups = new Map<string, string[]>();
	for (const line of left) {
		const place = (line.item_id !== null && stored[line.item_id]) || '';
		groups.set(place, [...(groups.get(place) ?? []), line.item_id === null ? line.name : (gear[line.item_id]?.name ?? 'An item that is missing')]);
	}
	return {
		total: packing.length, left: left.length,
		groups: [...groups].map(([place, names]) => ({ place, names })).sort((a, b) => Number(!a.place) - Number(!b.place) || a.place.localeCompare(b.place))
	};
}

/** The sources and links of a booking. `file` names a PDF that no link opens. */
function papersOf(plan: Plan, item: Item): Booking['papers'] {
	const sources = plan.sources.filter((s) => item.source_ids.includes(s.id));
	return [...sources, ...item.links.map((link) => ({ ...link, notes: '' }))].map(({ title, url, notes }) => {
		const link = sourceLink({ url, notes });
		return { title: title || hostOf(url), url: link, file: link ? '' : (/[^/]+\.pdf$/i.exec(notes.trim())?.[0] ?? '') };
	});
}
