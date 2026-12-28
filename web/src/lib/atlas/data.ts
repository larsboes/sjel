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
	fields: DataField[];
	/** What the owner can fill in. The database keeps it as one JSON text. */
	inside: DataField[];
};
export type DataModel = { groups: string[]; tables: DataTable[]; links: DataLink[] };

/** The links of one table, and the tables at their other ends. */
export function around(model: DataModel, id: string) {
	const out = model.links.filter((l) => l.from === id);
	const back = model.links.filter((l) => l.to === id && l.from !== id);
	return { out, back, near: new Set([...out.map((l) => l.to), ...back.map((l) => l.from)]) };
}
