import type { Database } from 'bun:sqlite';
import { isPackable } from '#lib/gear/lists.js';

/**
 * One item as the pages show it. The names follow the fields of the item notes. `rooms/Sources/RoomsKit` reads the
 * same fields for the native Gear screens.
 */
export type GearItem = {
	id: string;
	name: string;
	/** Changes with every change of the record. An edit names the one it started from. */
	revision: string;
	/** `clothing`. Lower case, `other` without one. */
	kind: string;
	/** `owned`, `wishlist`, `retired` or another word from the note. */
	status: string;
	brand: string;
	size: string;
	color: string;
	/** In centimetres. Null when nobody measured it. */
	width: number | null;
	depth: number | null;
	height: number | null;
	/** `location` without link brackets. An item in a shelf can leave it to the shelf. */
	location: string;
	/** The name of the shelf or box that holds the item. */
	container: string;
	scanObject: string;
	/** The ID of a stored picture, and the page that it came from. */
	picture: string;
	pictureSource: string;
	packing: Packing;
	wish: Wish;
};
export type Packing = {
	/** `ultralight`, `compact`, `medium`, `bulky`, `yes`, `no` or empty. */
	packable: string;
	/** `wearing`, `carry-on`, `main`, `checked` or empty. */
	bag: string;
	/** In grams. */
	weight: number | null;
	/** The kinds of trip. `all` means every trip. */
	tripTypes: string[];
};
export type Wish = {
	decision: string;
	next: string;
	/** 1 is the next thing to buy. */
	priority: number | null;
	price: number | null;
	shop: string;
	compare: string;
	/** The notes that collect wishes, such as a plan for one room. */
	plans: string[];
	blackFriday: boolean;
};

export type Fields = Record<string, unknown>;

/** A value as text. A list or an object gives an empty text. */
export function asText(value: unknown): string {
	if (typeof value === 'number' || typeof value === 'boolean') return String(value);
	const text = typeof value === 'string' ? value.trim() : '';
	return text === 'null' || text === '~' ? '' : text;
}
const word = (value: unknown) => asText(value).toLowerCase();
function asNumber(value: unknown): number | null {
	const text = asText(value);
	const number = Number(text);
	return text && Number.isFinite(number) ? number : null;
}
/** `[[Folder/Hall shelf|Shelf]]` names the note `Hall shelf`. Other text stays as it is. */
export function linkTarget(value: unknown): string {
	const text = asText(value);
	const inner = /^\[\[(.*)\]\]$/s.exec(text)?.[1];
	return inner === undefined ? text : (inner.split(/[|#]/)[0]!.split('/').at(-1) ?? '').trim();
}
const words = (value: unknown) =>
	Array.isArray(value) ? value.map((v) => word(v)).filter(Boolean) : [];
/** Only a web address becomes a link. */
export function webAddress(value: unknown): string {
	try {
		const url = new URL(asText(value));
		return ['http:', 'https:'].includes(url.protocol) && url.hostname ? url.href : '';
	} catch {
		return '';
	}
}

export function toItem(row: { id: string; name: string; hash: string }, fields: Fields): GearItem {
	return {
		id: row.id,
		name: row.name,
		revision: row.hash,
		kind: word(fields.category) || 'other',
		status: word(fields.status) || 'owned',
		brand: asText(fields.brand),
		size: asText(fields.size),
		color: asText(fields.color),
		width: asNumber(fields.width_cm),
		depth: asNumber(fields.depth_cm),
		height: asNumber(fields.height_cm),
		location: linkTarget(fields.location),
		container: linkTarget(fields.container),
		scanObject: asText(fields.scan_object),
		picture: asText(fields.picture),
		pictureSource: webAddress(fields.picture_source),
		packing: {
			packable: word(fields.packable),
			bag: word(fields.pack_location),
			weight: asNumber(fields.weight_g),
			tripTypes: words(fields.trip_types)
		},
		wish: {
			decision: asText(fields.purchase_decision),
			next: asText(fields.next),
			priority: asNumber(fields.priority),
			price: asNumber(fields.price_eur),
			shop: webAddress(fields.shop_url),
			compare: webAddress(fields.compare_url),
			plans: Array.isArray(fields.wish_groups)
				? fields.wish_groups.map(linkTarget).filter(Boolean)
				: [],
			blackFriday: word(fields.black_friday_review) === 'true'
		}
	};
}

type Row = { id: string; name: string; hash: string; fields: string };
const byName = (a: { name: string }, b: { name: string }) =>
	a.name.localeCompare(b.name, undefined, { sensitivity: 'base', numeric: true });

export function readItems(db: Database): GearItem[] {
	return db
		.query<Row, []>('select id, name, hash, fields from items')
		.all()
		.map((row) => toItem(row, JSON.parse(row.fields)))
		.sort(byName);
}

/** What a packing list needs of an item. */
export type PackingItem = { id: string; name: string; category: string; weight: number | null; bag: string; tripTypes: string[] };

/** The owned items that can go on a trip, by name. For the packing list inside a trip. */
export function packingItems(db: Database): PackingItem[] {
	return readItems(db)
		.filter(isPackable)
		.map(({ id, name, kind, packing }) => ({
			id,
			name,
			category: kind,
			weight: packing.weight,
			bag: packing.bag,
			tripTypes: packing.tripTypes
		}));
}

/** One record with everything that the import stored, for the page of an item. */
export function readRecord(db: Database, id: string) {
	const row = db
		.query<Row & { source: string; text: string; links: string; extra: string }, [string]>(
			'select id, name, hash, fields, source, text, links, extra from items where id = ?'
		)
		.get(id);
	if (!row) return null;
	const fields = JSON.parse(row.fields) as Fields;
	return {
		item: toItem(row, fields),
		source: row.source,
		text: row.text,
		fields,
		links: JSON.parse(row.links) as { in: string; text: string; id?: string | null }[],
		extra: JSON.parse(row.extra) as Fields
	};
}
