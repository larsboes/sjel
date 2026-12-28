/**
 * The fields that the owner can change, for each kind of record. The editor, the forms and the native apps use this
 * table. A record can hold other fields. They stay as they are.
 */
export const KINDS = ['items', 'places', 'people', 'tasks'] as const;
/** The records with one editor. A trip is a plan with its own service. */
export type RecordKind = (typeof KINDS)[number];
export const isKind = (value: string): value is RecordKind => (KINDS as readonly string[]).includes(value);

export type FieldType =
	/** One line, or several lines for `long`. */
	| 'text'
	| 'long'
	/** Stored in lower case. */
	| 'word'
	| 'words'
	| 'list'
	| 'choice'
	| 'whole'
	| 'number'
	| 'date'
	| 'address'
	/** `50.7, 7.1`, stored as a list of two numbers. */
	| 'point'
	/** The name of an item, stored as a link to it. */
	| 'shelf';
export type Field = {
	label: string;
	type: FieldType;
	choices?: string[];
	/** What the pages show for a record without the field. */
	unset?: string;
	/** The value can be a link to a note. The pages show its name. */
	linked?: boolean;
};

const summary: Field = { label: 'Summary', type: 'long' };
export const FIELDS: Record<RecordKind, Record<string, Field>> = {
	items: {
		status: { label: 'State', type: 'choice', choices: ['owned', 'wishlist', 'retired'], unset: 'owned' },
		category: { label: 'Kind', type: 'word', unset: 'other' },
		summary,
		brand: { label: 'Brand', type: 'text' },
		model: { label: 'Model', type: 'text' },
		size: { label: 'Size', type: 'text' },
		color: { label: 'Colour', type: 'text' },
		material: { label: 'Material', type: 'text' },
		quantity: { label: 'Number owned', type: 'whole' },
		barcode: { label: 'Barcode', type: 'text' },
		width_cm: { label: 'Width', type: 'whole' },
		depth_cm: { label: 'Depth', type: 'whole' },
		height_cm: { label: 'Height', type: 'whole' },
		location: { label: 'Room', type: 'text', linked: true },
		container: { label: 'Shelf', type: 'shelf', linked: true },
		scan_object: { label: 'Object in a room scan', type: 'text' },
		packable: { label: 'Packs', type: 'choice', choices: ['', 'ultralight', 'compact', 'medium', 'bulky', 'yes', 'no'] },
		pack_location: { label: 'Bag', type: 'choice', choices: ['', 'wearing', 'carry-on', 'main', 'checked'] },
		weight_g: { label: 'Weight', type: 'whole' },
		trip_types: { label: 'Kinds of trip', type: 'words' },
		added: { label: 'Added on', type: 'date' },
		purchased_at: { label: 'Bought on', type: 'date' },
		price_eur: { label: 'Price in euros', type: 'number' },
		purchase_decision: { label: 'Decision', type: 'text' },
		next: { label: 'Next step', type: 'text' },
		priority: { label: 'Buy next', type: 'whole' },
		shop_url: { label: 'Shop', type: 'address' },
		compare_url: { label: 'Compare', type: 'address' }
	},
	places: {
		summary,
		kind: { label: 'Kind', type: 'word' },
		status: { label: 'State', type: 'word' },
		coordinates: { label: 'Position (latitude, longitude)', type: 'point' },
		neighborhood: { label: 'Neighbourhood', type: 'text' },
		city: { label: 'City', type: 'text' },
		country: { label: 'Country', type: 'text' },
		url: { label: 'Website', type: 'address' },
		google_cid: { label: 'Google Maps CID', type: 'text' },
		google_url: { label: 'Google Maps', type: 'address' },
		osm_url: { label: 'OpenStreetMap source', type: 'address' },
		duration: { label: 'Time to plan', type: 'text' },
		cost: { label: 'Cost', type: 'text' },
		rating: { label: 'Rating', type: 'number' }
	},
	people: {
		summary,
		relation: { label: 'Relation', type: 'text' },
		company: { label: 'Company', type: 'text' },
		role: { label: 'Role', type: 'text' },
		home_base: { label: 'Lives in', type: 'text', linked: true },
		last_contact: { label: 'Last contact', type: 'date' },
		interests: { label: 'Interests', type: 'list' },
		skills: { label: 'Skills', type: 'list' },
		linkedin: { label: 'LinkedIn', type: 'address' }
	},
	tasks: {
		status: { label: 'State', type: 'choice', choices: ['open', 'doing', 'done', 'cancelled'], unset: 'open' },
		project: { label: 'Project', type: 'text' },
		priority: { label: 'Priority', type: 'choice', choices: ['now', 'soon', 'later'], unset: 'later' },
		due: { label: 'Due', type: 'date' },
		summary
	}
};
