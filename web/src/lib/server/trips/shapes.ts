import { RequestError } from '../body.js';
import { isPictureId } from '../life/pictures.js';
import { exactly, filled, flag, integer, list, nullable, number, object, optional, record, ShapeError, text, type Of, type Shape } from '../shape.js';
import { blankItem, blankOption, KINDS, OPTION_KINDS, OPTION_STATUS, STATES, type Change, type Item, type Option, type OptionChanges, type Operation, type Packed, type PackingChange } from '#lib/trips/model.js';
import { FIELD_TYPES, KIND_ICONS, type Value, type Values } from '#lib/trips/custom.js';
import { isPartial } from '#lib/trips/possible.js';
import { isDate, isTime, isZone } from '#lib/trips/time.js';

/** `object` drops a field that it does not know. A change must not lose one without a word, so this refuses it. */
const strict =
	<S extends Record<string, Shape<unknown>>>(fields: S): Shape<{ [K in keyof S]: Of<S[K]> }> =>
	(value, path) => {
		const known = object(fields)(value, path);
		if (Object.keys(value as object).some((key) => !Object.hasOwn(fields, key)))
			throw new ShapeError(`${path || 'The document'} has a field that the app does not know.`);
		return known;
	};
/** Only the fields that were sent. */
const some =
	<S extends Record<string, Shape<unknown>>>(fields: S): Shape<{ [K in keyof S]?: Of<S[K]> }> =>
	(value, path) => {
		const sent = Object.keys(object({})(value, path) && (value as object));
		const used = Object.fromEntries(Object.entries(fields).filter(([key]) => sent.includes(key)));
		return strict(used)(value, path) as { [K in keyof S]?: Of<S[K]> };
	};
const fail = (path: string, problem: string): never => {
	throw new ShapeError(`${path} ${problem}.`);
};
const upTo =
	(max: number, shape = text): Shape<string> =>
	(value, path) =>
		shape(value, path).length <= max ? (value as string) : fail(path, `has more than ${max} characters`);
const between =
	(min: number, max: number): Shape<number> =>
	(value, path) => {
		const n = integer(value, path);
		return n >= min && n <= max ? n : fail(path, `is not between ${min} and ${max}`);
	};
const oneOf =
	<const T extends string>(values: readonly T[]): Shape<T> =>
	(value, path) =>
		values.find((v) => v === value) ?? fail(path, `is not one of ${values.join(', ')}`);
const limited =
	<T>(shape: Shape<T>, max: number): Shape<T[]> =>
	(value, path) => {
		const all = list(shape)(value, path);
		return all.length <= max ? all : fail(path, `has more than ${max} entries`);
	};
const date: Shape<string> = (value, path) => (isDate(value) ? value : fail(path, 'is not a date'));
const time: Shape<string> = (value, path) => (isTime(value) ? value : fail(path, 'is not a time'));
const url: Shape<string> = (value, path) => {
	const parsed = URL.parse(upTo(2000)(value, path));
	return parsed && ['https:', 'http:'].includes(parsed.protocol)
		? (value as string)
		: fail(path, 'is not a web address that starts with https');
};
const partial: Shape<string> = (value, path) =>
	isPartial(value) ? value : fail(path, 'is not a year, a month or a day');
/** Not an ID that a page of the app has as its address, such as `/trips/compare`. */
const uuid: Shape<string> = (value, path) =>
	/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(text(value, path)) ? (value as string) : fail(path, 'is not a UUID in lower case');
const id = upTo(100, filled);
const name = upTo(200);
const long = upTo(100_000);

const LONGEST = 10_000;
const value: Shape<Value> = (v, path) =>
	(typeof v === 'string' && v.length <= LONGEST) || typeof v === 'boolean' || (typeof v === 'number' && Number.isFinite(v)) ? v : fail(path, 'is not a text, a number or true or false');
const values: Shape<Values> = (v, path) => {
	const all = record(value)(v, path);
	// The path must not show the name that was sent.
	return Object.keys(all).every((key) => key && key.length <= 100) ? all : fail(path, 'has a field with a wrong ID');
};
const googleId: Shape<string> = (v, path) => (/^[\w-]{10,300}$/.test(text(v, path)) ? (v as string) : fail(path, 'is not a place ID'));
const own = { custom_kind: id, fields: values, google_place_id: nullable(googleId) };
const itemFields = {
	...own,
	kind: oneOf(KINDS),
	title: name,
	place_id: nullable(id),
	location: name,
	destination: name,
	time: nullable(time),
	end_time: nullable(time),
	minutes: nullable(between(0, 100_000)),
	end_days: between(-1, 366),
	timezone: nullable(name),
	end_timezone: nullable(name),
	directions: long,
	notes: long,
	booking: name,
	links: limited(strict({ title: name, url }), 40),
	cost_minor: nullable(between(0, Number.MAX_SAFE_INTEGER)),
	currency: upTo(3),
	state: oneOf(STATES),
	source_ids: limited(id, 40),
	alternative_to: nullable(id)
};
/** Fields that were not sent get their empty value, so a proposal can stay short. */
const item: Shape<Item> = (value, path) => {
	const sent = some({ id, ...itemFields })(value, path);
	const { currency } = strictCurrency(sent, path);
	return blankItem(id(sent.id, `${path}.id`), { currency }, sent);
};
const strictCurrency = (sent: { currency?: string }, path: string) =>
	sent.currency ? { currency: sent.currency } : fail(`${path}.currency`, 'is missing');

const urlOrNone: Shape<string> = (value, path) => (value === '' ? '' : url(value, path));
const pictureOrNone: Shape<string> = (value, path) => (value === '' || isPictureId(text(value, path)) ? (value as string) : fail(path, 'is not the ID of a picture'));
const sourceFields = { title: upTo(200, filled), url: urlOrNone, notes: long };
/** A leg or a stay. The operation gives it its source, and it replaces nothing. */
const booking: Shape<Item> = (value, path) => {
	const { source_ids: _, alternative_to: __, ...fields } = itemFields;
	const sent = some({ id, ...fields, kind: oneOf(['stay', 'transport']) })(value, path);
	const kind = oneOf(['stay', 'transport'])(sent.kind, `${path}.kind`);
	return blankItem(id(sent.id, `${path}.id`), strictCurrency(sent, path), { ...sent, kind });
};
const windowFields = { from: partial, to: partial, note: name };
const questionFields = { text: upTo(500, filled), answer: long };
const optionFields = {
	...own,
	kind: oneOf(OPTION_KINDS),
	title: name,
	url: urlOrNone,
	location: name,
	destination: name,
	time: nullable(time),
	end_time: nullable(time),
	minutes: nullable(between(0, 100_000)),
	price_minor: nullable(between(0, Number.MAX_SAFE_INTEGER)),
	price_max_minor: nullable(between(0, Number.MAX_SAFE_INTEGER)),
	currency: upTo(3),
	price_note: name,
	noted_on: nullable(date),
	state: oneOf(['unverified', 'estimated', 'quoted']),
	stops: limited(strict({ name: upTo(200, filled), nights: between(0, 366) }), 60),
	note: long,
	status: oneOf(OPTION_STATUS),
	item_id: nullable(id)
};
/** `id`, `kind`, `title` and `currency` are needed. The rest gets its empty value. */
const option: Shape<Option> = (value, path) => {
	const sent = some({ id, ...optionFields })(value, path) as OptionChanges & { id?: string };
	const { currency } = strictCurrency(sent, path);
	return blankOption(id(sent.id, `${path}.id`), { currency }, { ...sent, kind: optionFields.kind(sent.kind, `${path}.kind`), title: upTo(200, filled)(sent.title, `${path}.title`) });
};
const before = optional<string | null | undefined>(nullable(id), undefined);

const kindFields = { name: upTo(60, filled), icon: oneOf(KIND_ICONS), like: oneOf(KINDS), removed: flag };
const fieldChoices = limited(upTo(200, filled), 50);
const entryFields = { text: upTo(1000, filled), done: flag };

const operations: { [T in Operation['type']]: Shape<Extract<Operation, { type: T }>> } = {
	update_trip: strict({
		type: exactly('update_trip'),
		changes: some({
			title: name,
			status: name,
			timezone: name,
			currency: upTo(3),
			budget_minor: nullable(between(0, Number.MAX_SAFE_INTEGER)),
			types: limited(upTo(50, filled), 20),
			notes: long,
			length: nullable(strict({ min: between(1, 366), max: between(1, 366) })),
			sample: flag,
			picture: pictureOrNone
		})
	}),
	set_dates: strict({ type: exactly('set_dates'), start: nullable(date), end: nullable(date), move_days: flag }),
	add_day: strict({ type: exactly('add_day'), day: strict({ id, title: name }) }),
	update_day: strict({ type: exactly('update_day'), day_id: id, changes: some({ title: name, notes: long }) }),
	move_day: strict({ type: exactly('move_day'), day_id: id, to: between(0, 366) }),
	remove_day: strict({ type: exactly('remove_day'), day_id: id }),
	add_item: strict({ type: exactly('add_item'), day_id: id, item, before }),
	add_booking: strict({ type: exactly('add_booking'), date, item: booking, source: strict({ id, ...sourceFields, url }) }),
	update_item: strict({ type: exactly('update_item'), item_id: id, changes: some(itemFields) }),
	move_item: strict({ type: exactly('move_item'), item_id: id, day_id: id, before }),
	remove_item: strict({ type: exactly('remove_item'), item_id: id }),
	choose_item: strict({ type: exactly('choose_item'), item_id: id }),
	add_source: strict({ type: exactly('add_source'), source: strict({ id, ...sourceFields }) }),
	update_source: strict({ type: exactly('update_source'), source_id: id, changes: some(sourceFields) }),
	remove_source: strict({ type: exactly('remove_source'), source_id: id }),
	add_window: strict({ type: exactly('add_window'), window: strict({ id, ...windowFields }) }),
	update_window: strict({ type: exactly('update_window'), window_id: id, changes: some(windowFields) }),
	remove_window: strict({ type: exactly('remove_window'), window_id: id }),
	add_question: strict({ type: exactly('add_question'), question: strict({ id, ...questionFields }) }),
	update_question: strict({ type: exactly('update_question'), question_id: id, changes: some(questionFields) }),
	remove_question: strict({ type: exactly('remove_question'), question_id: id }),
	add_option: strict({ type: exactly('add_option'), option }),
	update_option: strict({ type: exactly('update_option'), option_id: id, changes: some(optionFields) }),
	remove_option: strict({ type: exactly('remove_option'), option_id: id }),
	add_kind: strict({ type: exactly('add_kind'), kind: strict({ id, ...kindFields, removed: optional(flag, false) }) }),
	update_kind: strict({ type: exactly('update_kind'), kind_id: id, changes: some(kindFields) }),
	remove_kind: strict({ type: exactly('remove_kind'), kind_id: id }),
	add_field: strict({ type: exactly('add_field'), field: strict({ id, name: upTo(100, filled), type: oneOf(FIELD_TYPES), choices: optional(fieldChoices, []), on: id, removed: optional(flag, false) }) }),
	update_field: strict({ type: exactly('update_field'), field_id: id, changes: some({ name: upTo(100, filled), choices: fieldChoices, removed: flag }) }),
	move_field: strict({ type: exactly('move_field'), field_id: id, before: nullable(id) }),
	remove_field: strict({ type: exactly('remove_field'), field_id: id }),
	set_field: (v, path) => {
		const sent = some({ type: exactly('set_field'), field_id: id, item_id: id, option_id: id, value: nullable(value) })(v, path);
		if (sent.item_id !== undefined && sent.option_id !== undefined) fail(path, 'names an item and an option');
		return { ...sent, type: 'set_field', field_id: id(sent.field_id, `${path}.field_id`), value: nullable(value)(sent.value, `${path}.value`) };
	},
	add_section: strict({ type: exactly('add_section'), section: strict({ id, type: oneOf(['checklist', 'text']), title: upTo(60, filled) }) }),
	update_section: strict({ type: exactly('update_section'), section_id: id, changes: some({ title: upTo(60, filled), text: long }) }),
	remove_section: strict({ type: exactly('remove_section'), section_id: id }),
	arrange_sections: strict({ type: exactly('arrange_sections'), order: limited(id, 50), hidden: limited(id, 50) }),
	add_entry: strict({ type: exactly('add_entry'), section_id: id, entry: strict({ id, ...entryFields }) }),
	update_entry: strict({ type: exactly('update_entry'), section_id: id, entry_id: id, changes: some(entryFields) }),
	remove_entry: strict({ type: exactly('remove_entry'), section_id: id, entry_id: id })
};
const typed =
	<T>(shapes: Record<string, Shape<T>>): Shape<T> =>
	(value, path) => {
		const { type } = object({ type: text })(value, path);
		if (!Object.hasOwn(shapes, type)) return fail(`${path}.type`, 'is not known');
		return shapes[type]!(value, path);
	};

const packed: Shape<Packed> = strict({
	id,
	item_id: nullable(id),
	name,
	count: between(1, 99),
	packed: flag
});

const MAX_OPERATIONS = 200;
const change: Shape<Change> = strict({
	base_revision: between(0, Number.MAX_SAFE_INTEGER),
	summary: upTo(500, filled),
	operations: limited(typed<Operation>(operations), MAX_OPERATIONS),
	change_id: optional<string | undefined>(upTo(100, filled), undefined)
});
const restore = strict({
	base_revision: between(0, Number.MAX_SAFE_INTEGER),
	revision: between(0, Number.MAX_SAFE_INTEGER),
	change_id: optional<string | undefined>(upTo(100, filled), undefined)
});
const create = strict({
	title: upTo(200, filled),
	start: nullable(date),
	end: nullable(date),
	timezone: name,
	currency: upTo(3),
	/** With an ID of the sender, a repeated request makes no second trip. */
	id: optional<string | undefined>(uuid, undefined),
	operations: optional(limited(typed<Operation>(operations), MAX_OPERATIONS), [])
});
/** A moment with its distance to UTC, such as `2030-05-02T09:05+02:00`. The time is the one on the clock at that place. */
const moment: Shape<string> = (value, path) =>
	/^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[+-]\d\d:\d\d)$/.test(text(value, path)) && Number.isFinite(Date.parse(value as string)) ? (value as string) : fail(path, 'is not a moment such as 2030-05-02T09:05+02:00');
const zone: Shape<string> = (value, path) => (isZone(value) ? value : fail(path, 'is not a time zone'));
const ticketLeg = strict({ id: uuid, title: upTo(200, filled), from: upTo(200, filled), to: upTo(200, filled), departs: moment, arrives: moment, booking: name, notes: name });
const ticket = strict({
	/** Of the sender. The same ticket again changes nothing. */
	id: uuid,
	/** The ID of a trip, `new`, or `auto` for the trip that has these days and otherwise a new one. */
	trip: id,
	/** Of a new trip. */
	title: upTo(200, filled),
	/** The zone of the phone, for the clocks and for a new trip. */
	timezone: zone,
	currency: (value: unknown, path: string) => (/^[A-Z]{3}$/.test(text(value, path)) ? (value as string) : fail(path, 'is not a currency')),
	/** Where the PDF is. */
	file: upTo(500),
	legs: (value: unknown, path: string) => {
		const legs = limited(ticketLeg, 20)(value, path);
		if (!legs.length) return fail(path, 'has no journey');
		legs.forEach((leg, i) => Date.parse(leg.arrives) > Date.parse(leg.departs) || fail(`${path}[${i}]`, 'arrives before it departs'));
		return legs;
	}
});
const arrival = strict({
	trip_id: id, item_id: upTo(500, filled), code: name, arrived_at: moment, planned_at: moment,
	expected_at: nullable(moment),
	/** What the live source said. */
	live: nullable(strict({ delay_minutes: integer, cancelled: flag, platform: nullable(name), platform_changed: flag, note: nullable(upTo(500)) }))
});
const degrees = (most: number): Shape<number> => (v, path) => {
	const n = number(v, path);
	return Math.abs(n) <= most ? n : fail(path, 'is not on the earth');
};
const points = strict({ points: limited(strict({ id: googleId, lat: degrees(90), lon: degrees(180) }), 500) });
const packingChange: Shape<PackingChange> = typed<PackingChange>({
	outfit: strict({ type: exactly('outfit'), revision: filled, entries: limited(packed, 500) }),
	'undo-outfit': strict({ type: exactly('undo-outfit'), entries: limited(packed, 500) }),
	add: strict({ type: exactly('add'), entries: limited(packed, 500) }),
	set: (value, path) => {
		const sent = some({ type: exactly('set'), id, packed: flag, count: between(1, 99) })(value, path);
		return { ...sent, type: 'set', id: id(sent.id, `${path}.id`) };
	},
	remove: strict({ type: exactly('remove'), ids: limited(id, 500) })
});

const parser =
	<T>(shape: Shape<T>) =>
	(value: unknown): T => {
		try {
			return shape(value, '');
		} catch (error) {
			if (error instanceof ShapeError) throw new RequestError(422, error.message.replace(/^\./, ''));
			throw error;
		}
	};
export const parseChange = parser(change);
export const parseRestore = parser(restore);
export const parseCreate = parser(create);
export const parsePackingChange = parser(packingChange);
export const parsePoints = (value: unknown) => parser(points)(value).points;
export type NewTrip = Of<typeof create>;
export const parseTicket = parser(ticket);
export type Ticket = Of<typeof ticket>;
export type TicketLeg = Ticket['legs'][number];
export const parseArrivals = (value: unknown) => parser(strict({ arrivals: limited(arrival, 500) }))(value).arrivals;
export type NewArrival = Of<typeof arrival>;
export const parseHidden = parser(strict({ trip_id: id, item_id: upTo(500, filled), arrived_at: moment, removed: flag }));
