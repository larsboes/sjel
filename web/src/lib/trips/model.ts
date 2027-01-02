/** The plan of one trip. The server checks it and stores it, and the page and the offline copy show it. */

import { blankCustom, type Custom, type Entry, type OwnField, type OwnKind, type Section, type Value, type Values } from './custom.js';

export const KINDS = ['stay', 'transport', 'activity', 'note'] as const;
export type Kind = (typeof KINDS)[number];
export const KIND_LABELS: Record<Kind, string> = {
	stay: 'Stay',
	transport: 'Transport',
	activity: 'Activity',
	note: 'Note'
};

/** How sure a price or a booking is. The last two need a source. */
export const STATES = ['unverified', 'estimated', 'quoted', 'confirmed'] as const;
export type State = (typeof STATES)[number];
export const STATE_LABELS: Record<State, string> = {
	unverified: 'Not checked',
	estimated: 'Estimate',
	quoted: 'Quoted',
	confirmed: 'Confirmed'
};
export const NEEDS_SOURCE: readonly State[] = ['quoted', 'confirmed'];

/** Suggestions. A trip from the vault can have another word, and it stays. */
export const TRIP_STATES = ['idea', 'planned', 'booked', 'done', 'cancelled'];

/** What someone finds while looking around. A route is a whole way through the trip, with its nights. */
export const OPTION_KINDS = ['flight', 'train', 'stay', 'activity', 'route'] as const;
export type OptionKind = (typeof OPTION_KINDS)[number];
export const OPTION_LABELS: Record<OptionKind, string> = {
	flight: 'Flights',
	train: 'Trains',
	stay: 'Stays',
	activity: 'Activities',
	route: 'Routes'
};
export const OPTION_STATUS = ['idea', 'favourite', 'out'] as const;
export type OptionStatus = (typeof OPTION_STATUS)[number];
export const STATUS_LABELS: Record<OptionStatus, string> = { idea: 'Idea', favourite: 'Favourite', out: 'Out' };

export type Link = { title: string; url: string };

export type Item = {
	id: string;
	kind: Kind;
	title: string;
	/** The ID of a place record. The plan does not copy its fields. */
	place_id: string | null;
	/** Where it is, or where a transport starts. */
	location: string;
	/** Where a transport ends. */
	destination: string;
	/** `HH:MM` on the clock at that place. */
	time: string | null;
	end_time: string | null;
	/** How long it takes, when the times are not known yet. */
	minutes: number | null;
	/** Nights of a stay, or the days between departure and arrival. */
	end_days: number;
	/** Null means the zone of the trip, or for the end the zone of the start. */
	timezone: string | null;
	end_timezone: string | null;
	directions: string;
	notes: string;
	booking: string;
	links: Link[];
	/** In the smallest unit of the currency. Null when nobody knows the price. */
	cost_minor: number | null;
	currency: string;
	state: State;
	source_ids: string[];
	/** The item that this one could replace. An alternative is not part of the total. */
	alternative_to: string | null;
} & Own;

/** Only there when it is set, because the release before refuses a new item with a field that it does not know. */
export type Own = {
	/** The ID of an own kind, which is like `kind`. */
	custom_kind?: string;
	/** Values of own fields by their ID. */
	fields?: Values;
	/** The place on the Google map. Google allows to store this ID, and nothing else of the place is stored. */
	google_place_id?: string | null;
};

export type Day = {
	id: string;
	date: string | null;
	title: string;
	notes: string;
	/** The position of the day note in the vault that this day came from. */
	origin: number | null;
	items: Item[];
};

export type Source = { id: string; title: string; url: string; notes: string };

/** One possible time. Both ends are a year, a month or a day, such as `2027`, `2027-05` or `2027-05-14`. */
export type Window = { id: string; from: string; to: string; note: string };

/** Days, for a trip whose dates are open. */
export type Length = { min: number; max: number };

/** Something to decide. It is open while it has no answer. */
export type Question = { id: string; text: string; answer: string };

/**
 * One entry of the shortlist. The owner or a tool writes it down by hand. The server never opens the link.
 * Everything but `id`, `kind`, `title` and `currency` has an empty value when it is not sent.
 */
export type Option = {
	id: string;
	kind: OptionKind;
	title: string;
	url: string;
	/** Where it is, or where it starts. */
	location: string;
	destination: string;
	time: string | null;
	end_time: string | null;
	minutes: number | null;
	price_minor: number | null;
	/** The upper end, when the price is a range. */
	price_max_minor: number | null;
	currency: string;
	/** What the price covers, such as `per night` or `two people, return`. */
	price_note: string;
	/** The day on which the price and the duration were read. They age. */
	noted_on: string | null;
	state: Exclude<State, 'confirmed'>;
	/** The nights at each stop. Only a route has them. */
	stops: { name: string; nights: number }[];
	note: string;
	status: OptionStatus;
	/** The item that it became in the plan. */
	item_id: string | null;
} & Own;

export type Plan = {
	/** A release that does not know the format shows nothing of it and refuses to write. */
	format: 1;
	title: string;
	status: string;
	start: string | null;
	end: string | null;
	timezone: string;
	/** For the budget and as the first choice of a new item. */
	currency: string;
	budget_minor: number | null;
	/** Kinds of trip, such as `beach`, in the words of `trip_types` in the items. */
	types: string[];
	notes: string;
	days: Day[];
	sources: Source[];
	/** Possible times while the dates are open. They stay after the choice. */
	windows: Window[];
	length: Length | null;
	shortlist: Option[];
	questions: Question[];
	/** An example that came with the app. The owner can keep it as a trip of their own. */
	sample: boolean;
	/** The ID of a stored picture, or an empty text. It leads the list of trips and Home. */
	picture: string;
	custom: Custom;
};

export type Place = {
	id: string;
	name: string;
	kind: string;
	lat: number | null;
	lon: number | null;
};

/** The kinds of a place to sleep. The kind is a free word of the owner. */
const STAY = /\b(hotel|hostel|hut|cabin|campsite|camping|guest ?house|apartment|bnb|stay|accommodation|unterkunft|pension)\b/i;
export const isStay = (kind: string) => STAY.test(kind);
/** An item for a saved place. A place to sleep covers one night. */
export const itemAt = (place: Place, id: string, plan: Pick<Plan, 'currency'>, changes: ItemChanges = {}): Item =>
	blankItem(id, plan, { ...changes, place_id: place.id, kind: isStay(place.kind) ? 'stay' : 'activity' });

/** An item record with only what packing needs. */
export type Gear = {
	id: string;
	name: string;
	category: string;
	bag: string;
	/** In grams. */
	weight: number | null;
	/** The kinds of trip. `all` fits every trip. */
	tripTypes: string[];
	/** How many of it there are. */
	quantity: number;
};

/** One line of the packing list: an item record, or a free text. */
export type Packed = {
	id: string;
	item_id: string | null;
	name: string;
	count: number;
	packed: boolean;
};

/** What the vault note said, field by field, with everything that the plan has no place for. */
export type Original = {
	source: string;
	imported: string;
	parts: { title: string; fields: { name: string; value: string }[]; text: string }[];
};

export type Home = 'app' | 'vault';

/** When a journey ended, as the owner said on the phone. */
export type Arrival = { arrived_at: string; /** Against the plan at that time. Negative is early. */ delay_minutes: number };

export type TripView = {
	id: string;
	/** Who holds the trip. A trip that was made here never came from the vault. */
	home: Home;
	/** Only a trip that was made here can be deleted here. */
	deletable: boolean;
	/** 0 is the note from the vault. Each change in the app adds one. */
	revision: number;
	/** Why the trip is read-only, or null when it can be changed. */
	locked: string | null;
	plan: Plan;
	places: Record<string, Place>;
	/** Places saved for this trip but not yet scheduled on a day. */
	loose: string[];
	packing: Packed[];
	gear: Record<string, Gear>;
	/** The last arrival of an item by its ID. A copy that a browser saved before this has none. */
	arrivals?: Record<string, Arrival>;
};

export type TripSummary = {
	id: string;
	title: string;
	status: string;
	start: string | null;
	end: string | null;
	timezone: string;
	days: number;
	home: Home;
	windows: Window[];
	length: Length | null;
	sample: boolean;
	/** The ID of a stored picture, or an empty text. */
	picture: string;
	/** Avoid offering a train shortcut to a hidden shortlist. */
	ideasHidden?: boolean;
	/** A newer release wrote it, so this one cannot open it. */
	newer: boolean;
};

/** A trip that can take a booking, with what a tool needs to choose the right one. */
export type BookingTrip = Pick<TripSummary, 'id' | 'title' | 'timezone'> & {
	start: string;
	end: string;
	currency: string;
	revision: number;
	/** The links of the sources that its items name, so that a tool finds what is already there. */
	booked: { url: string; item_id: string }[];
};

export type TripChanges = Partial<
	Pick<Plan, 'title' | 'status' | 'timezone' | 'currency' | 'budget_minor' | 'types' | 'notes' | 'length' | 'sample' | 'picture'>
>;
export type ItemChanges = Partial<Omit<Item, 'id'>>;

export type OptionChanges = Partial<Omit<Option, 'id'>>;

export type Operation =
	| { type: 'update_trip'; changes: TripChanges }
	/** With `move_days` the whole plan moves with the first day. */
	| { type: 'set_dates'; start: string | null; end: string | null; move_days: boolean }
	| { type: 'add_day'; day: { id: string; title: string } }
	| { type: 'update_day'; day_id: string; changes: Partial<Pick<Day, 'title' | 'notes'>> }
	/** The dates stay where they are, and the content moves to position `to`. */
	| { type: 'move_day'; day_id: string; to: number }
	| { type: 'remove_day'; day_id: string }
	/** Without `before` the item goes where its time fits. Null is the end of the day. */
	| { type: 'add_item'; day_id: string; item: Item; before?: string | null }
	/** A leg or a stay from a mail, on the day with this date. Its source is the link to the mail. The same booking counts once. */
	| { type: 'add_booking'; date: string; item: Item; source: Source }
	| { type: 'update_item'; item_id: string; changes: ItemChanges }
	| { type: 'move_item'; item_id: string; day_id: string; before?: string | null }
	| { type: 'remove_item'; item_id: string }
	/** The alternative takes the place of the item that it could replace, which becomes an alternative. */
	| { type: 'choose_item'; item_id: string }
	| { type: 'add_source'; source: Source }
	| { type: 'update_source'; source_id: string; changes: Partial<Omit<Source, 'id'>> }
	| { type: 'remove_source'; source_id: string }
	| { type: 'add_window'; window: Window }
	| { type: 'update_window'; window_id: string; changes: Partial<Omit<Window, 'id'>> }
	| { type: 'remove_window'; window_id: string }
	| { type: 'add_question'; question: Question }
	| { type: 'update_question'; question_id: string; changes: Partial<Omit<Question, 'id'>> }
	| { type: 'remove_question'; question_id: string }
	/** Stable: a browser extension may send it one day. */
	| { type: 'add_option'; option: Option }
	| { type: 'update_option'; option_id: string; changes: OptionChanges }
	| { type: 'remove_option'; option_id: string }
	| { type: 'add_kind'; kind: OwnKind }
	| { type: 'update_kind'; kind_id: string; changes: Partial<Omit<OwnKind, 'id'>> }
	/** The kind and its fields go away when nothing uses them. Else they stay and are not offered any more. */
	| { type: 'remove_kind'; kind_id: string }
	| { type: 'add_field'; field: OwnField }
	/** The type of a field never changes, so a value never loses its meaning. */
	| { type: 'update_field'; field_id: string; changes: Partial<Pick<OwnField, 'name' | 'choices' | 'removed'>> }
	| { type: 'move_field'; field_id: string; before: string | null }
	| { type: 'remove_field'; field_id: string }
	/** Of an item, of an entry of the shortlist or, without both, of the trip. Null clears it. */
	| { type: 'set_field'; field_id: string; item_id?: string; option_id?: string; value: Value | null }
	| { type: 'add_section'; section: Pick<Section, 'id' | 'type' | 'title'> }
	| { type: 'update_section'; section_id: string; changes: Partial<Pick<Section, 'title' | 'text'>> }
	| { type: 'remove_section'; section_id: string }
	| { type: 'arrange_sections'; order: string[]; hidden: string[] }
	| { type: 'add_entry'; section_id: string; entry: Entry }
	| { type: 'update_entry'; section_id: string; entry_id: string; changes: Partial<Omit<Entry, 'id'>> }
	| { type: 'remove_entry'; section_id: string; entry_id: string };

/** What the page sends, and what an assistant could propose for the owner to apply as a whole. */
export type Change = { base_revision: number; summary: string; operations: Operation[]; change_id?: string };

export type PackingChange =
	| { type: 'outfit'; revision: string; entries: Packed[] }
	| { type: 'undo-outfit'; entries: Packed[] }
	| { type: 'add'; entries: Packed[] }
	| { type: 'set'; id: string; packed?: boolean; count?: number }
	| { type: 'remove'; ids: string[] };

export function blankItem(id: string, plan: Pick<Plan, 'currency'>, changes: ItemChanges = {}): Item {
	return {
		id,
		kind: 'activity',
		title: '',
		place_id: null,
		location: '',
		destination: '',
		time: null,
		end_time: null,
		minutes: null,
		end_days: changes.kind === 'stay' ? 1 : 0,
		timezone: null,
		end_timezone: null,
		directions: '',
		notes: '',
		booking: '',
		links: [],
		cost_minor: null,
		currency: plan.currency,
		state: 'unverified',
		source_ids: [],
		alternative_to: null,
		...changes
	};
}

export function blankOption(id: string, plan: Pick<Plan, 'currency'>, changes: OptionChanges = {}): Option {
	return {
		id,
		kind: 'activity',
		title: '',
		url: '',
		location: '',
		destination: '',
		time: null,
		end_time: null,
		minutes: null,
		price_minor: null,
		price_max_minor: null,
		currency: plan.currency,
		price_note: '',
		noted_on: null,
		state: 'unverified',
		stops: [],
		note: '',
		status: 'idea',
		item_id: null,
		...changes
	};
}

export function blankPlan(changes: Partial<Plan> & Pick<Plan, 'title' | 'timezone' | 'currency'>): Plan {
	return {
		format: 1,
		status: 'idea',
		start: null,
		end: null,
		budget_minor: null,
		types: [],
		notes: '',
		days: [],
		sources: [],
		windows: [],
		length: null,
		shortlist: [],
		questions: [],
		sample: false,
		picture: '',
		custom: blankCustom(),
		...changes
	};
}

/** A plan from an earlier release has no value for what came later. */
export function completePlan(stored: Plan): Plan {
	const plan = blankPlan(stored);
	plan.days = plan.days.map((day) => ({ ...day, items: day.items.map((item) => ({ ...item, minutes: item.minutes ?? null })) }));
	plan.shortlist = plan.shortlist.map((option) => ({ ...option, price_max_minor: option.price_max_minor ?? null }));
	return plan;
}

/** An item without its own name has the name of its place. */
export const nameOf = (item: Pick<Item, 'title' | 'place_id'>, places: Record<string, Place>): string =>
	item.title || (item.place_id !== null && places[item.place_id]?.name) || 'A place that is missing';

/** The page of an item record. */
export const gearHref = (id: string) => `/gear/${encodeURIComponent(id)}`;
