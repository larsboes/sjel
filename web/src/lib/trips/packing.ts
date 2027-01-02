import type { Gear, Packed, Plan } from './model.js';

export const BAGS: Record<string, string> = {
	wearing: 'Wearing',
	'carry-on': 'Carry-on',
	main: 'Main bag',
	checked: 'Checked bag'
};
const capital = (text: string) => text && text[0]!.toUpperCase() + text.slice(1);

export type Group = { title: string; lines: Packed[] };

export type By = 'bag' | 'category' | 'place';
const WITHOUT: Record<By, string> = { bag: 'No bag yet', category: 'Other', place: 'No place yet' };

/** The lines by bag, by category or by the place where `stored` keeps the item. A free text and a missing item have none of them, so they come last. */
export function groupLines(packing: Packed[], gear: Record<string, Gear>, by: By, stored: Record<string, string> = {}): Group[] {
	const groups = new Map<string, Packed[]>();
	for (const line of packing) {
		const item = line.item_id === null ? undefined : gear[line.item_id];
		const key = (by === 'place' ? item && stored[item.id] : item?.[by]) ?? '';
		groups.set(key, [...(groups.get(key) ?? []), line]);
	}
	const known = Object.keys(BAGS);
	const rank = (key: string) => (!key ? 99 : known.includes(key) ? known.indexOf(key) : 50);
	return [...groups]
		.sort(([a], [b]) => (by === 'bag' ? rank(a) - rank(b) : Number(!a) - Number(!b)) || a.localeCompare(b))
		.map(([key, lines]) => ({ title: (by === 'bag' && BAGS[key]) || capital(key) || WITHOUT[by], lines }));
}

/** The items for these kinds of trip. An item for `all` trips always fits. */
export function suggested(choices: Gear[], plan: Pick<Plan, 'types'>, packing: Packed[]): Gear[] {
	const listed = new Set(packing.map((p) => p.item_id));
	return choices.filter(
		(c) => !listed.has(c.id) && (c.tripTypes.includes('all') || c.tripTypes.some((t) => plan.types.includes(t)))
	);
}

/** One for each day, as far as the owner has that many. An item that exists once goes once. */
export const countFor = (item: Pick<Gear, 'quantity'>, days: number) => Math.max(1, Math.min(item.quantity, days));
