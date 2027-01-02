/** The data of this app as a class diagram: one box for each table, and what each one points to. */
export type DataField = { name: string; label: string; type: string; key: boolean; optional: boolean };
export type DataLink = {
	from: string;
	to: string;
	/** The fields that hold the link. */
	via: string;
	/** The database refuses a link to nothing. The others are only a convention of the app. */
	enforced: boolean;
};
export type DataTable = {
	id: string;
	title: string;
	summary: string;
	group: string;
	rows: number;
	/** Who may change it, for the records that can still belong to the vault. */
	owner: 'vault' | 'app' | null;
	/** Most recent edit timestamp in `record_changes`, if any. */
	latestChange: string | null;
	fields: DataField[];
	/** What the owner can fill in. The database keeps it as one JSON text. */
	inside: DataField[];
};
export type BrokenRef = {
	kind: string;
	id: string;
	name: string;
	field: string;
	missingId: string;
	href: string;
};
/** Structural health counts and offending record links for the authenticated `/atlas/data` screen. */
export type DataHealth = {
	brokenLinks: number;
	itemsWithoutRoom: number;
	brokenByKind: Record<string, number>;
	brokenRefs: BrokenRef[];
	itemsMissingRoom: { id: string; name: string; href: string }[];
};
/** What the diagram draws: the tables, or the kinds of records. */
export type Chart = {
	groups: string[];
	boxes: { id: string; title: string; group: string; count?: number }[];
	/** A solid line is stored, a dashed one is not. */
	links: { from: string; to: string; solid: boolean }[];
};
export type DataModel = { groups: string[]; tables: DataTable[]; links: DataLink[] };

/** The links of one box, and the boxes at their other ends. */
export function around<L extends { from: string; to: string }>(model: { links: L[] }, id: string) {
	const out = model.links.filter((l) => l.from === id);
	const back = model.links.filter((l) => l.to === id && l.from !== id);
	return { out, back, near: new Set([...out.map((l) => l.to), ...back.map((l) => l.from)]) };
}
