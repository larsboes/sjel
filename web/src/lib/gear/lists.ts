import type { GearItem, readRecord } from '../server/gear/items.js';
import { matcher, type Option } from '../ui/filter.js';

const same = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();
const collator = new Intl.Collator('en', { sensitivity: 'base', numeric: true });
export const isPackable = (item: GearItem) =>
	item.status === 'owned' && !['', 'no', 'false'].includes(item.packing.packable);
export const title = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);

/** Where each item is. An item without a room is in the room of its shelf, and a box can be on a shelf. */
export class Places {
	#byName = new Map<string, GearItem>();
	#holders: Set<string>;
	readonly rooms: string[];
	readonly shelves: string[];

	constructor(items: GearItem[]) {
		for (const item of items)
			if (!this.#byName.has(item.name.toLowerCase())) this.#byName.set(item.name.toLowerCase(), item);
		this.#holders = new Set(items.map((i) => i.container.toLowerCase()).filter(Boolean));
		const unique = (names: string[]) =>
			[...new Map(names.filter(Boolean).map((n) => [n.toLowerCase(), n])).values()].sort(collator.compare);
		this.rooms = unique(items.map((i) => i.location));
		this.shelves = unique(items.map((i) => this.#byName.get(i.container.toLowerCase())?.name ?? i.container));
	}

	room(item: GearItem): string {
		const seen = new Set<GearItem>();
		let current: GearItem | undefined = item;
		// Two boxes can name each other.
		while (current && !current.location && !seen.has(current)) {
			seen.add(current);
			current = this.#byName.get(current.container.toLowerCase());
		}
		return current?.location ?? '';
	}

	/** The shelf whose group shows the item. A shelf that holds something is in its own group. */
	shelf(item: GearItem): string {
		if (item.container) return this.#byName.get(item.container.toLowerCase())?.name ?? item.container;
		return this.#holders.has(item.name.toLowerCase()) ? item.name : '';
	}
	/** The item that is this shelf, when there is one. */
	holder(name: string): GearItem | undefined {
		return this.#byName.get(name.toLowerCase());
	}
}

/** `40 × 30 × 20 cm`, as width, depth and height. */
export function measures(item: GearItem): string {
	const { width, depth, height } = item;
	if (!width || !depth) return '';
	return `${[width, depth, ...(height ? [height] : [])].join(' × ')} cm`;
}
export const describe = (item: GearItem) =>
	[item.brand, item.size].filter(Boolean).join(' · ') || measures(item);

export type Row = {
	id: string;
	name: string;
	revision: string;
	detail: string;
	status: string;
	room: string;
	picture: string;
};
export type Section = { title: string; groups: { title: string; rows: Row[] }[]; count: number };

export type Filters = { search: string; status: string; kind: string; room: string; shelf: string };
/** The value of a filter for items that have none. A room cannot have this name, because it is a link sign. */
export const NONE = '[]';

/** The address of the picture of an item, or an empty text. */
export type Pictures = (id: string) => string;

const matchesText = (search: string, places: Places) => {
	const matches = matcher(search);
	return (i: GearItem) =>
		matches(i.name, i.brand, i.kind, i.color, i.size, places.room(i), places.shelf(i));
};
const counted = (items: GearItem[], of: (i: GearItem) => string) => {
	const counts = new Map<string, { label: string; count: number }>();
	for (const item of items) {
		const label = of(item);
		const key = label.toLowerCase();
		const known = counts.get(key);
		if (known) known.count++;
		else counts.set(key, { label, count: 1 });
	}
	return counts;
};

/** Every choice of one filter, counted with the other filters on. The chosen one stays, also at zero. */
function choices(items: GearItem[], of: (i: GearItem) => string, none: string, chosen: string, make = (s: string) => s): Option[] {
	const found = counted(items, of);
	const empty = found.get('');
	found.delete('');
	const options = [...found.values()]
		.sort((a, b) => collator.compare(a.label, b.label))
		.map(({ label, count }) => ({ value: label, label: make(label), count }));
	if (empty) options.push({ value: NONE, label: none, count: empty.count });
	if (chosen && !options.some((o) => same(o.value, chosen)))
		options.push({ value: chosen, label: chosen === NONE ? none : make(chosen), count: 0 });
	return options;
}

const keeps = (wanted: string, value: string) => !wanted || same(value, wanted === NONE ? '' : wanted);

export function gearList(items: GearItem[], filters: Filters, grouping: string, picture: Pictures) {
	const places = new Places(items);
	const found = items.filter(matchesText(filters.search, places));
	const tests = {
		status: (i: GearItem) => keeps(filters.status, i.status),
		kind: (i: GearItem) => keeps(filters.kind, i.kind),
		room: (i: GearItem) => keeps(filters.room, places.room(i)),
		shelf: (i: GearItem) => keeps(filters.shelf, places.shelf(i))
	};
	/** The items that all filters but this one keep. */
	const without = (name: keyof typeof tests | '') =>
		found.filter((i) => Object.entries(tests).every(([key, test]) => key === name || test(i)));
	const shown = without('');
	const states = counted(without('status'), (i) => i.status);
	const order = ['owned', 'wishlist', 'retired'];
	const statuses = [...new Set([...order, ...states.keys(), ...(filters.status ? [filters.status.toLowerCase()] : [])])];
	return {
		total: items.length,
		count: shown.length,
		statuses: [
			{ value: '', label: 'All', count: without('status').length },
			...statuses
				.map((value) => ({ value, label: title(value), count: states.get(value)?.count ?? 0 }))
				.filter((o) => o.count || o.value === filters.status || o.value === 'owned')
		] satisfies Option[],
		kinds: choices(without('kind'), (i) => i.kind, 'No kind', filters.kind, title),
		rooms: choices(without('room'), (i) => places.room(i), 'No room', filters.room),
		shelves: choices(without('shelf'), (i) => places.shelf(i), 'Not in a shelf', filters.shelf),
		places: {
			rooms: places.rooms,
			shelves: places.shelves.map((name) => {
				const holder = places.holder(name);
				return { name, room: holder ? places.room(holder) : '' };
			})
		},
		sections: sections(shown, places, grouping, picture)
	};
}

const toRow = (places: Places, picture: Pictures) => (item: GearItem): Row => ({
	id: item.id,
	name: item.name,
	revision: item.revision,
	detail: describe(item) || title(item.kind),
	status: item.status,
	room: places.room(item),
	picture: picture(item.id)
});

/** The groups of the native Gear screen: by room and then shelf, by kind, or one list. */
export function sections(shown: GearItem[], places: Places, grouping: string, picture: Pictures): Section[] {
	const row = toRow(places, picture);
	const section = (name: string, groups: { title: string; items: GearItem[] }[]): Section => ({
		title: name,
		groups: groups.map((g) => ({ title: g.title, rows: g.items.map(row) })),
		count: groups.reduce((n, g) => n + g.items.length, 0)
	});
	if (!shown.length) return [];
	if (grouping === 'none') return [section('', [{ title: '', items: shown }])];
	if (grouping === 'kind')
		return [...Map.groupBy(shown, (i) => i.kind)]
			.sort(([a], [b]) => collator.compare(a, b))
			.map(([kind, items]) => section(title(kind), [{ title: '', items }]));
	const inside = (items: GearItem[]) => {
		const shelves = Map.groupBy(items, (i) => places.shelf(i));
		const loose = shelves.get('') ?? [];
		shelves.delete('');
		const groups = [...shelves]
			.sort(([a], [b]) => collator.compare(a, b))
			// The shelf itself comes first.
			.map(([name, list]) => ({
				title: name,
				items: [...list.filter((i) => i.name === name), ...list.filter((i) => i.name !== name)]
			}));
		const furniture = loose.filter((i) => i.scanObject);
		const rest = loose.filter((i) => !i.scanObject);
		if (furniture.length) groups.push({ title: 'Furniture', items: furniture });
		if (rest.length) groups.push({ title: groups.length ? 'Not in a shelf' : '', items: rest });
		return groups;
	};
	const rooms = Map.groupBy(shown, (i) => places.room(i).toLowerCase());
	const homeless = rooms.get('');
	rooms.delete('');
	return [
		...[...rooms.values()]
			.map((items) => section(places.room(items[0]!), inside(items)))
			.sort((a, b) => collator.compare(a.title, b.title)),
		...(homeless ? [section('No room', inside(homeless))] : [])
	];
}

// --- Wishlist --------------------------------------------------------------------------------------

export type WishRow = Row & {
	kind: string;
	decision: string;
	next: string;
	priority: number | null;
	price: number | null;
	shop: string;
	compare: string;
};

const wordsOf = (name: string) => new Set(name.toLowerCase().match(/[\p{L}\d]{4,}/gu) ?? []);

/** The wishes without a decision, by name, each with the owned items of its kind. Items with a word in common come first. */
export function openWishes(items: GearItem[]) {
	const owned = Map.groupBy(items.filter((i) => i.status === 'owned').sort((a, b) => collator.compare(a.name, b.name)), (i) => i.kind);
	return items
		.filter((i) => i.status === 'wishlist' && !i.wish.decision && !i.wish.priority)
		.sort((a, b) => collator.compare(a.name, b.name))
		.map((item) => {
			const words = wordsOf(item.name);
			const shared = (other: GearItem) => wordsOf(other.name).intersection(words).size;
			return { item, mine: (owned.get(item.kind) ?? []).toSorted((a, b) => shared(b) - shared(a)) };
		});
}

/** What each answer writes. `wishlist` lists "Deferred" after what is watched. A retired item leaves the wishlist but stays in Gear. */
export function answers(items: GearItem[]) {
	const last = Math.max(0, ...items.filter((i) => i.status === 'wishlist').map((i) => i.wish.priority ?? 0));
	return {
		buy: { priority: String(last + 1), purchase_decision: 'Buy' },
		later: { purchase_decision: 'Deferred' },
		drop: { status: 'retired', purchase_decision: 'Dropped' }
	};
}

export function wishlist(items: GearItem[], search: string, filter: string, picture: Pictures) {
	const places = new Places(items);
	const wishes = items.filter((i) => i.status === 'wishlist');
	const found = wishes.filter(matchesText(search, places));
	const plans = counted(found.flatMap((i) => i.wish.plans.map((plan) => ({ ...i, name: plan }))), (i) => i.name);
	const inPlan = (i: GearItem) => i.wish.plans.some((plan) => same(`plan:${plan}`, filter));
	const keep = (i: GearItem) =>
		!filter || (filter === 'black-friday' ? i.wish.blackFriday : filter.startsWith('plan:') ? inPlan(i) : i.kind === filter);
	const shown = found.filter(keep);
	const options: Option[] = [
		{ value: '', label: 'All', count: found.length },
		...[...plans.values()]
			.sort((a, b) => b.count - a.count || collator.compare(a.label, b.label))
			.map((p) => ({ value: `plan:${p.label}`, label: p.label, count: p.count })),
		{ value: 'black-friday', label: 'Black Friday', count: found.filter((i) => i.wish.blackFriday).length },
		...choices(found, (i) => i.kind, '', '', title)
	].filter((o) => !o.value || o.count);
	if (!options.some((o) => same(o.value, filter)))
		options.push({ value: filter, label: title(filter.replace(/^plan:/, '')), count: 0 });

	const row = toRow(places, picture);
	const make = (list: GearItem[]) =>
		list.map(
			(i): WishRow => ({
				...row(i),
				kind: title(i.kind),
				...{ decision: i.wish.decision, next: i.wish.next, priority: i.wish.priority },
				...{ price: i.wish.price, shop: i.wish.shop, compare: i.wish.compare }
			})
		);
	const queued = (i: GearItem) => (i.wish.priority ?? 0) > 0;
	const deferred = (i: GearItem) => i.wish.decision.toLowerCase().startsWith('deferred');
	const watched = (i: GearItem) => !queued(i) && !deferred(i) && Boolean(i.wish.shop || i.wish.compare);
	const rest = Map.groupBy(shown.filter((i) => !queued(i) && !watched(i)), (i) => i.kind);
	const groups = [
		{
			title: 'Buy next',
			rows: make(
				shown.filter(queued).sort((a, b) => a.wish.priority! - b.wish.priority! || collator.compare(a.name, b.name))
			)
		},
		{ title: 'Watching', rows: make(shown.filter(watched)) },
		...[...rest]
			.sort(([a], [b]) => collator.compare(a, b))
			.map(([kind, list]) => ({ title: title(kind), rows: make(list) }))
	].filter((g) => g.rows.length);
	return { total: wishes.length, count: shown.length, options, groups };
}

// --- Packing ---------------------------------------------------------------------------------------

export const BAGS: [string, string][] = [
	['wearing', 'Wearing'],
	['carry-on', 'Carry-on'],
	['main', 'Main bag'],
	['checked', 'Checked bag'],
	['', 'No bag yet']
];

/** What fits these kinds of trip, by bag. No choice shows every packable item. */
export function packing(items: GearItem[], types: string[]) {
	const packable = items.filter(isPackable);
	const wanted = new Set(types.map((t) => t.toLowerCase()));
	const shown = packable.filter(
		(i) =>
			!wanted.size ||
			i.packing.tripTypes.includes('all') ||
			i.packing.tripTypes.some((t) => wanted.has(t))
	);
	const bags = Map.groupBy(shown, (i) => i.packing.bag);
	const others = [...bags.keys()].filter((bag) => !BAGS.some(([known]) => known === bag)).sort();
	const order = [...BAGS.slice(0, -1), ...others.map((b): [string, string] => [b, title(b)]), BAGS.at(-1)!];
	const grams = (list: GearItem[]) => list.reduce((sum, i) => sum + Math.max(0, i.packing.weight ?? 0), 0);
	return {
		total: packable.length,
		count: shown.length,
		types: [...new Set([...packable.flatMap((i) => i.packing.tripTypes), ...wanted])]
			.filter((t) => t !== 'all')
			.sort(collator.compare)
			.map((value) => ({
				value,
				label: title(value),
				count: packable.filter((i) => i.packing.tripTypes.some((t) => t === value || t === 'all')).length
			})),
		weight: {
			bags: grams(shown.filter((i) => i.packing.bag !== 'wearing')),
			worn: grams(bags.get('wearing') ?? []),
			/** Without a weight, so the sums are too low by these. */
			unknown: shown.filter((i) => !(Number(i.packing.weight) > 0)).length
		},
		bags: order
			.filter(([bag]) => bags.has(bag))
			.map(([bag, name]) => ({
				title: name,
				weight: grams(bags.get(bag)!),
				rows: bags.get(bag)!.map((i) => ({ id: i.id, name: i.name, detail: describe(i), weight: i.packing.weight }))
			}))
	};
}

// --- One item --------------------------------------------------------------------------------------

/** Every value that the import stored, as text. The page shows them all, so none is lost from sight. */
const plainText = (value: unknown): string =>
	Array.isArray(value)
		? value.map(plainText).join(', ')
		: value && typeof value === 'object'
			? JSON.stringify(value)
			: String(value ?? '');

export function itemPage(items: GearItem[], record: NonNullable<ReturnType<typeof readRecord>>, picture: Pictures) {
	const places = new Places(items);
	const { item } = record;
	const row = toRow(places, picture);
	const known = new Set(items.map((i) => i.id));
	const holder = item.container ? places.holder(item.container) : undefined;
	const field = ([name, value]: [string, unknown]) => ({ name, value: plainText(value) });
	const words = (of: (i: GearItem) => string[]) => [...new Set(items.flatMap(of))].filter(Boolean).sort(collator.compare);
	return {
		item,
		room: places.room(item),
		shelf: { name: places.shelf(item) === item.name ? '' : places.shelf(item), id: holder?.id ?? '' },
		measures: measures(item),
		picture: picture(item.id),
		holds: items.filter((i) => i.container && same(i.container, item.name) && i.id !== item.id).map(row),
		text: record.text,
		links: record.links.map((l) => ({
			text: plainText(l.text),
			/** Only an item has a page here. */
			item: l.id && known.has(l.id) ? l.id : ''
		})),
		source: record.source,
		fields: Object.entries(record.fields).map(field),
		extra: Object.entries(record.extra).map(field),
		choices: {
			rooms: places.rooms,
			shelves: [...new Set([...places.shelves, ...items.filter((i) => i.scanObject).map((i) => i.name)])]
				.filter((name) => !same(name, item.name))
				.sort(collator.compare),
			kinds: words((i) => [i.kind]),
			tripTypes: words((i) => i.packing.tripTypes)
		}
	};
}
