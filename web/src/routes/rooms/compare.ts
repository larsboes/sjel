import { changesOf, type Piece } from './plan.js';

/** The name of the room without a layout. */
export const SCAN = 'As scanned';

/** A measured item or wish that a room can try. */
export type Thing = {
	id: string;
	name: string;
	wish: boolean;
	w: number;
	d: number;
	h: number;
	/** The colour in the 3D model, or an empty text. */
	tint: string;
	price: number | null;
};
/** `price` is null when nobody knows it. Something owned costs nothing more. */
export type Added = { id: string; label: string; owned: boolean; price: number | null };
export type Summary = { cost: number; unpriced: number; added: Added[]; moved: string; away: string };

/** `2 × Chair, Table` */
const tally = (pieces: Piece[]) => [...Map.groupBy(pieces, (p) => p.label)].map(([label, same]) => (same.length > 1 ? `${same.length} × ${label}` : label)).join(', ');

/** What a layout changes and what its wishes cost. */
export function summaryOf(pieces: Piece[], scan: Piece[], things: Thing[]): Summary {
	const known = new Map(things.map((t) => [t.id, t]));
	const added = pieces
		.filter((p) => p.added && !p.away)
		.map((p) => {
			const thing = known.get(p.item);
			const owned = thing?.wish === false;
			return { id: p.id, label: p.label, owned, price: owned ? 0 : (thing?.price ?? null) };
		});
	const moved = new Set(changesOf(pieces, scan).moved.map((m) => m.id));
	return {
		cost: added.reduce((sum, a) => sum + (a.price ?? 0), 0),
		unpriced: added.filter((a) => a.price === null).length,
		added,
		moved: tally(pieces.filter((p) => moved.has(p.id) && !p.away)),
		away: tally(pieces.filter((p) => p.away))
	};
}

export const tintsOf = (things: Thing[]): Record<string, string> => Object.fromEntries(things.filter((t) => t.tint).map((t) => [t.id, t.tint]));
