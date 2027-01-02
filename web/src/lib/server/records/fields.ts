/**
 * The fields that the owner can change, for each kind of record. The editor, the forms and the native apps use this
 * table. A record can hold other fields. They stay as they are.
 */
export const KINDS = ['items', 'places', 'people', 'tasks', 'goals', 'pins', 'events', 'outfits', 'projects', 'hours', 'reading', 'applications', 'books', 'recipes'] as const;
/** The records with one editor. A trip is a plan with its own service. */
export type RecordKind = (typeof KINDS)[number];
/** The kinds that came from notes. Notes name their records, so two of them cannot have the same name. */
export const NOTE_KINDS = ['items', 'places', 'people'] as const;
export const isNoteKind = (kind: RecordKind): kind is (typeof NOTE_KINDS)[number] => (NOTE_KINDS as readonly string[]).includes(kind);
export const isKind = (value: string): value is RecordKind => (KINDS as readonly string[]).includes(value);

/** Source details accompany a new capture. Editing a record cannot rewrite its history. */
export const ON_CREATE: Partial<Record<RecordKind, string[]>> = { reading: ['source', 'saved_at', 'feed_id', 'entry_id', 'commit_url'] };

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
	/** `19:30` */
	| 'time'
	/** `2027-01-05T09:00`, in the time of the owner's place. */
	| 'moment'
	/** Several dates, the newest first. */
	| 'days'
	/** Parts of a day, such as `09:00-17:00`, in order and without an overlap. The last one can end at `24:00`. */
	| 'ranges'
	| 'address'
	/** `50.7, 7.1`, stored as a list of two numbers. */
	| 'point'
	/** The name of an item, stored as a link to it. */
	| 'shelf'
	| 'year'
	/** A whole number on a canvas, which can be negative. */
	| 'offset'
	/** The ID of a stored picture. */
	| 'picture'
	/** The ID of a record of the kind `of`, or several. An ID stays when its record goes, so undo brings the link back. */
	| 'record'
	| 'records'
	/** Pages of the app and web addresses. */
	| 'links';
export type Field = {
	label: string;
	type: FieldType;
	choices?: string[];
	of?: RecordKind;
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
		compare_url: { label: 'Compare', type: 'address' },
		picture: { label: 'Picture', type: 'picture' },
		/** The page that the picture came from. Empty for a photo of my own. */
		picture_source: { label: 'Picture from', type: 'address' }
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
		can_host: { label: 'I can stay there', type: 'choice', choices: ['', 'yes', 'ask', 'no'] },
		coordinates: { label: 'Position (latitude, longitude)', type: 'point' },
		last_contact: { label: 'Last contact', type: 'date' },
		interests: { label: 'Interests', type: 'list' },
		skills: { label: 'Skills', type: 'list' },
		linkedin: { label: 'LinkedIn', type: 'address' }
	},
	tasks: {
		status: { label: 'State', type: 'choice', choices: ['idea', 'open', 'doing', 'done', 'cancelled'], unset: 'open' },
		project: { label: 'Project', type: 'text' },
		priority: { label: 'Priority', type: 'choice', choices: ['now', 'soon', 'later'], unset: 'later' },
		due: { label: 'Due', type: 'date' },
		/** When the task is done, the server adds the next one. */
		repeat: { label: 'Repeats', type: 'choice', choices: ['', 'daily', 'weekly', 'monthly', 'yearly'] },
		remind_at: { label: 'Remind me', type: 'moment' },
		/** The iPhone alerts on arriving there, from the due day on. */
		remind_place: { label: 'Remind me at', type: 'record', of: 'places' },
		minutes: { label: 'Minutes to plan', type: 'whole' },
		/** The server sets it with the state, so the week review knows what got done. */
		closed_on: { label: 'Closed on', type: 'date' },
		goal: { label: 'Goal', type: 'record', of: 'goals' },
		url: { label: 'Link', type: 'address' },
		summary
	},
	goals: {
		status: { label: 'State', type: 'choice', choices: ['open', 'done', 'dropped'], unset: 'open' },
		focus: { label: 'In focus', type: 'choice', choices: ['no', 'yes'], unset: 'no' },
		area: { label: 'Area', type: 'word' },
		by: { label: 'Until the end of', type: 'year' },
		target_eur: { label: 'Funding target in euros (optional)', type: 'number' },
		why: { label: 'Why', type: 'long' },
		done_when: { label: 'Done when', type: 'long' },
		cover: { label: 'Picture', type: 'record', of: 'pins' },
		pins: { label: 'From the board', type: 'records', of: 'pins' },
		links: { label: 'Belongs to', type: 'links' }
	},
	/** The position and size are the ones of JSON Canvas, so a board can go to Obsidian and back. */
	pins: {
		area: { label: 'Area', type: 'word' },
		why: { label: 'Why', type: 'long' },
		picture: { label: 'Picture', type: 'picture' },
		line: { label: 'Line', type: 'long' },
		url: { label: 'Link', type: 'address' },
		x: { label: 'From the left', type: 'offset' },
		y: { label: 'From the top', type: 'offset' },
		width: { label: 'Width', type: 'whole' },
		height: { label: 'Height', type: 'whole' },
		order: { label: 'Order', type: 'whole' }
	},
	/** Something to go to, from a link. The verdict is the owner's. The day and the times are the ones at the venue. */
	events: {
		verdict: { label: 'Verdict', type: 'choice', choices: ['', 'go', 'maybe', 'not'] },
		/** `music`, `festival`. The page of the event names it. */
		kind: { label: 'Kind', type: 'word' },
		day: { label: 'Day', type: 'date' },
		time: { label: 'Starts at', type: 'time' },
		end_day: { label: 'Last day', type: 'date' },
		end_time: { label: 'Ends at', type: 'time' },
		venue: { label: 'Venue', type: 'text' },
		city: { label: 'City', type: 'text' },
		country: { label: 'Country', type: 'text' },
		coordinates: { label: 'Position (latitude, longitude)', type: 'point' },
		price: { label: 'Price', type: 'text' },
		url: { label: 'Link', type: 'address' },
		reason: { label: 'Reason', type: 'long' },
		summary
	},
	/** The method is the Markdown text of the record. */
	recipes: {
		category: { label: 'Category', type: 'text' },
		servings: { label: 'Servings', type: 'text' },
		ingredients: { label: 'Ingredients', type: 'long' },
		source: { label: 'Source', type: 'text' },
		url: { label: 'Source link', type: 'address' },
		picture: { label: 'Picture', type: 'picture' },
		summary
	},
	/** Clothes that go together. The pieces are items. */
	outfits: {
		pieces: { label: 'Pieces', type: 'records', of: 'items' },
		occasion: { label: 'Occasion', type: 'word' },
		planned: { label: 'Planned for', type: 'date' },
		worn: { label: 'Worn on', type: 'days' },
		summary
	},
	/** The state of a project. Its long text stays in a Markdown note, where the work changes it. */
	projects: {
		status: { label: 'State', type: 'choice', choices: ['open', 'waiting', 'later', 'done', 'dropped'], unset: 'open' },
		/** 1 is the most important. */
		priority: { label: 'Priority', type: 'choice', choices: ['1', '2', '3'] },
		next: { label: 'Next step', type: 'text' },
		due: { label: 'Due', type: 'date' },
		goal: { label: 'Goal', type: 'record', of: 'goals' },
		/** The path of a Git repository below ~/Developer. Several projects can be a part of one. */
		repository: { label: 'Repository', type: 'text' },
		links: { label: 'Belongs to', type: 'links' },
		summary
	},
	/** When I work and when I have time. One record for a weekday, or for one date that differs. `#lib/hours` reads them. */
	hours: {
		weekday: { label: 'Every', type: 'choice', choices: ['', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'] },
		date: { label: 'Only on', type: 'date' },
		work: { label: 'Work', type: 'ranges' },
		free: { label: 'Free', type: 'ranges' }
	},
	reading: {
		url: { label: 'Link', type: 'address' },
		reason: { label: 'Why save this?', type: 'long' },
		status: { label: 'State', type: 'choice', choices: ['unread', 'kept', 'dismissed'], unset: 'unread' }
	},
	/** Something that I apply for: a programme, a scholarship, a job. Its long texts stay in Markdown. */
	applications: {
		status: { label: 'State', type: 'choice', choices: ['idea', 'drafting', 'submitted', 'accepted', 'rejected', 'ineligible', 'withdrawn', 'expired'], unset: 'idea' },
		kind: { label: 'Kind', type: 'choice', choices: ['', 'programme', 'scholarship', 'fellowship', 'grant', 'job', 'talk'] },
		provider: { label: 'Provider', type: 'text' },
		deadline: { label: 'Deadline', type: 'date' },
		next: { label: 'Next step', type: 'text' },
		submitted_on: { label: 'Submitted on', type: 'date' },
		starts: { label: 'Starts on', type: 'date' },
		value_eur: { label: 'Value in euros', type: 'number' },
		fit: { label: 'Fit, from 1 to 10', type: 'whole' },
		goal: { label: 'Goal', type: 'record', of: 'goals' },
		url: { label: 'Link', type: 'address' },
		summary
	},
	/** A book that I want to read, read now or have read. The file of a book is no part of it. */
	books: {
		status: { label: 'State', type: 'choice', choices: ['want', 'reading', 'read', 'stopped'], unset: 'want' },
		author: { label: 'Author', type: 'text' },
		started: { label: 'Started on', type: 'date' },
		finished: { label: 'Finished on', type: 'date' },
		rating: { label: 'Rating, from 1 to 5', type: 'whole' },
		idea: { label: 'The idea that I carry', type: 'long' },
		goal: { label: 'Goal', type: 'record', of: 'goals' },
		url: { label: 'Link', type: 'address' },
		summary
	}
};
/** More goals than this are a list, not a focus. */
export const MOST_IN_FOCUS = 3;
