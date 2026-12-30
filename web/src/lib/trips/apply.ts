import type { Day, Item, ItemChanges, Operation, Option, OptionChanges, Plan } from './model.js';
import { NEEDS_SOURCE } from './model.js';
import { addDays, daysBetween, isDate, isZone, moment } from './time.js';
import { isCurrency } from './money.js';
import { fits, holders, isUsed, OPTION_LIKE, ownKind, type OwnKind, type Value } from './custom.js';
import { isOrdered, isPartial } from './possible.js';

/** A change that the plan does not allow. The message is for the person, and never holds content of the trip. */
export class ChangeError extends Error {}
const refuse = (message: string): never => {
	throw new ChangeError(message);
};

export const MAX_DAYS = 366;

export const mainItems = (day: Day): Item[] => day.items.filter((i) => i.alternative_to === null);
export const alternativesOf = (day: Day, id: string): Item[] =>
	day.items.filter((i) => i.alternative_to === id);

export function findItem(plan: Plan, id: string): { day: Day; item: Item; index: number } | undefined {
	for (const [index, day] of plan.days.entries()) {
		const item = day.items.find((i) => i.id === id);
		if (item) return { day, item, index };
	}
}
const needItem = (plan: Plan, id: string) =>
	findItem(plan, id) ?? refuse('This item is not in the trip any more.');
const needDay = (plan: Plan, id: string) =>
	plan.days.find((d) => d.id === id) ?? refuse('This day is not in the trip any more.');

/** Puts an item before another one. Without `before` it goes before the first item with a later time. */
function place(day: Day, moved: Item[], before: string | null | undefined): void {
	const time = moved[0]!.time;
	const next =
		before === undefined
			? time && day.items.find((i) => i.alternative_to === null && i.time !== null && i.time > time)?.id
			: before;
	const at = next ? day.items.findIndex((i) => i.id === next) : day.items.length;
	if (at < 0) refuse('The item to put it before is not in this day any more.');
	day.items.splice(at, 0, ...moved);
}

/** Takes an item out of its day, together with its alternatives. */
function take(day: Day, item: Item): Item[] {
	const taken = [item, ...alternativesOf(day, item.id)];
	day.items = day.items.filter((i) => !taken.includes(i));
	return taken;
}

const emptyDay = (id: string, date: string | null): Day => ({
	id,
	date,
	title: '',
	notes: '',
	origin: null,
	items: []
});
const isEmpty = (day: Day) => !day.title && !day.notes && day.origin === null && !day.items.length;

/** Adds the dates of the trip that have no day. A gap of a year is a typing mistake, so it stays empty. */
export function fillDays(days: Day[], start: string | null, end: string | null): Day[] {
	if (!start || !end || daysBetween(start, end) >= MAX_DAYS) return days;
	const result = [...days];
	for (let date = start; date <= end; date = addDays(date, 1)) {
		if (result.some((d) => d.date === date)) continue;
		const later = result.findIndex((d) => d.date !== null && d.date > date);
		result.splice(later < 0 ? result.length : later, 0, emptyDay(`date-${date}`, date));
	}
	return result;
}

function setDates(plan: Plan, start: string | null, end: string | null, moveDays: boolean): void {
	if ((start === null) !== (end === null)) refuse('Give the trip a first and a last day, or neither.');
	if (start && end) {
		if (end < start) refuse('The last day is before the first day.');
		if (daysBetween(start, end) >= MAX_DAYS) refuse(`A trip has at most ${MAX_DAYS} days.`);
	}
	if (!start) for (const day of plan.days) day.date = null;
	else if (plan.days.every((d) => d.date === null))
		plan.days.forEach((day, i) => {
			const date = addDays(start, i);
			if (date <= end!) day.date = date;
		});
	else if (moveDays && plan.start) {
		const by = daysBetween(plan.start, start);
		for (const day of plan.days) if (day.date) day.date = addDays(day.date, by);
	}
	plan.start = start;
	plan.end = end;
	if (start && end) {
		const inside = (day: Day) => day.date !== null && day.date >= start && day.date <= end;
		// A day with content stays, also outside the dates. The page shows it as outside.
		plan.days = fillDays(plan.days.filter((d) => inside(d) || !isEmpty(d)), start, end);
	}
}

function removeDay(plan: Plan, day: Day): void {
	const { start, end } = plan;
	if (day.date && start && end && day.date >= start && day.date <= end) {
		if (start === end) refuse('A trip with dates keeps at least one day.');
		if (day.date === end) plan.end = addDays(end, -1);
		else if (day.date === start) plan.start = addDays(start, 1);
		else refuse('Only the first or the last day can go. Move this day to the end first.');
	}
	plan.days = plan.days.filter((d) => d !== day);
}

/**
 * True when an item of the same mail has the same kind, day and time. An unknown time matches each one.
 * So the way back in one mail is another booking, and a second click is not.
 */
export function hasBooking(plan: Plan, { date, item, source }: Extract<Operation, { type: 'add_booking' }>): boolean {
	const same = new Set(plan.sources.filter((s) => s.url === source.url).map((s) => s.id));
	return plan.days.some((day) => day.date === date && day.items.some((i) =>
		i.kind === item.kind && i.source_ids.some((id) => same.has(id)) && (!i.time || !item.time || i.time === item.time)
	));
}

function applyOne(plan: Plan, op: Operation): void {
	switch (op.type) {
		case 'update_trip':
			Object.assign(plan, op.changes);
			return;
		case 'set_dates':
			return setDates(plan, op.start, op.end, op.move_days);
		case 'add_day': {
			const day = emptyDay(op.day.id, null);
			day.title = op.day.title;
			if (plan.end) plan.end = day.date = addDays(plan.end, 1);
			const at = day.date ? plan.days.findIndex((d) => d.date !== null && d.date > day.date!) : -1;
			plan.days.splice(at < 0 ? plan.days.length : at, 0, day);
			return;
		}
		case 'update_day':
			Object.assign(needDay(plan, op.day_id), op.changes);
			return;
		case 'move_day': {
			const day = needDay(plan, op.day_id);
			const dates = plan.days.map((d) => d.date);
			const others = plan.days.filter((d) => d !== day);
			others.splice(Math.max(0, op.to), 0, day);
			others.forEach((d, i) => (d.date = dates[i]!));
			plan.days = others;
			return;
		}
		case 'remove_day':
			return removeDay(plan, needDay(plan, op.day_id));
		case 'add_item':
			return place(needDay(plan, op.day_id), [withKind(plan, structuredClone(op.item))], op.before);
		case 'add_booking': {
			const day = plan.days.find((d) => d.date === op.date) ?? refuse('This trip has no day on the date of the booking.');
			if (hasBooking(plan, op)) refuse('This booking is already in the trip.');
			// A second booking of the same mail shares the source.
			const known = plan.sources.find((s) => s.url === op.source.url);
			if (!known) plan.sources.push({ ...op.source });
			return place(day, [{ ...withKind(plan, structuredClone(op.item)), source_ids: [(known ?? op.source).id] }], undefined);
		}
		case 'update_item': {
			const { day, item } = needItem(plan, op.item_id);
			const timeBefore = item.time;
			changeEntry(plan, item, op.changes);
			if (item.time !== timeBefore && item.time && item.alternative_to === null)
				place(day, take(day, item), undefined);
			return;
		}
		case 'move_item': {
			const { day, item } = needItem(plan, op.item_id);
			if (item.alternative_to) refuse('An alternative moves with the item that it could replace.');
			const target = needDay(plan, op.day_id);
			if (op.before === item.id) return;
			place(target, take(day, item), op.before);
			return;
		}
		case 'remove_item': {
			const { day, item } = needItem(plan, op.item_id);
			if (alternativesOf(day, item.id).length)
				refuse('This item has alternatives. Choose one of them or remove them first.');
			take(day, item);
			return;
		}
		case 'choose_item': {
			const { day, item } = needItem(plan, op.item_id);
			const old = day.items.find((i) => i.id === item.alternative_to);
			if (!old) return refuse('This item is already part of the plan.');
			const mains = mainItems(day);
			const after = mains[mains.indexOf(old) + 1]?.id ?? null;
			const group = take(day, old).filter((i) => i !== item);
			item.alternative_to = null;
			for (const other of group) other.alternative_to = item.id;
			// It keeps the place in the order, unless its own time says otherwise.
			place(day, [item, ...group], item.time ? undefined : after);
			return;
		}
		case 'add_source':
			plan.sources.push({ ...op.source });
			return;
		case 'update_source':
			Object.assign(
				plan.sources.find((s) => s.id === op.source_id) ?? refuse('This source is not in the trip any more.'),
				op.changes
			);
			return;
		case 'remove_source':
			if (plan.days.some((d) => d.items.some((i) => i.source_ids.includes(op.source_id))))
				refuse('An item still uses this source.');
			plan.sources = plan.sources.filter((s) => s.id !== op.source_id);
			return;
		case 'add_window':
			plan.windows.push({ ...op.window });
			return;
		case 'update_window':
			Object.assign(needIn(plan.windows, op.window_id, 'time'), op.changes);
			return;
		case 'remove_window':
			plan.windows = without(plan.windows, op.window_id, 'time');
			return;
		case 'add_question':
			plan.questions.push({ ...op.question });
			return;
		case 'update_question':
			Object.assign(needIn(plan.questions, op.question_id, 'question'), op.changes);
			return;
		case 'remove_question':
			plan.questions = without(plan.questions, op.question_id, 'question');
			return;
		case 'add_option':
			plan.shortlist.push(checkRange(withKind(plan, structuredClone(op.option))));
			return;
		case 'update_option':
			{
				const option = needIn(plan.shortlist, op.option_id, 'shortlist entry');
				changeEntry(plan, option, op.changes);
				if ('price_minor' in op.changes || 'price_max_minor' in op.changes) checkRange(option);
			}
			return;
		case 'remove_option':
			plan.shortlist = without(plan.shortlist, op.option_id, 'shortlist entry');
			return;
		default:
			applyCustom(plan, op);
	}
}

/** The built-in kind follows the own one. */
function withKind<T extends Item | Option>(plan: Plan, entry: T): T {
	if (entry.custom_kind === undefined) return entry;
	const { like } = needIn(plan.custom.kinds, entry.custom_kind, 'kind');
	const isOption = 'item_id' in entry;
	// A flight and a train are both a way to travel, so either can stay.
	if (!(isOption && like === 'transport' && entry.kind === 'flight')) entry.kind = isOption ? OPTION_LIKE[like] : like;
	return entry;
}
function changeEntry(plan: Plan, entry: Item | Option, changes: ItemChanges | OptionChanges): void {
	Object.assign(entry, changes);
	if (entry.google_place_id === null) delete entry.google_place_id;
	if (changes.custom_kind !== undefined) withKind(plan, entry);
	// A built-in kind alone replaces the own one.
	else if (changes.kind !== undefined) delete entry.custom_kind;
}
function checkRange(option: Option): Option {
	const { price_minor: from, price_max_minor: to } = option;
	if (to !== null && (from === null || to < from)) refuse('The upper price needs a lower one below it.');
	return option;
}

type CustomOperation = Extract<Operation, { type: `${string}_kind` | `${string}_field` | `${string}_section` | `${string}_entry` | 'arrange_sections' }>;
function applyCustom(plan: Plan, op: CustomOperation): void {
	const { custom } = plan;
	switch (op.type) {
		case 'add_kind':
			custom.kinds.push({ ...op.kind });
			return;
		case 'update_kind': {
			const kind = needIn(custom.kinds, op.kind_id, 'kind');
			const users = usersOf(plan, kind);
			Object.assign(kind, op.changes);
			for (const entry of users) withKind(plan, entry);
			return;
		}
		case 'remove_kind': {
			const kind = needIn(custom.kinds, op.kind_id, 'kind');
			for (const field of custom.fields.filter((f) => f.on === kind.id)) removeField(plan, field.id);
			const named = [...plan.days.flatMap((d) => d.items), ...plan.shortlist].some((e) => e.custom_kind === kind.id);
			if (named || custom.fields.some((f) => f.on === kind.id)) kind.removed = true;
			else custom.kinds = without(custom.kinds, kind.id, 'kind');
			return;
		}
		case 'add_field':
			custom.fields.push({ ...op.field, choices: [...op.field.choices] });
			return;
		case 'update_field':
			Object.assign(needIn(custom.fields, op.field_id, 'field'), op.changes);
			return;
		case 'move_field': {
			const field = needIn(custom.fields, op.field_id, 'field');
			if (op.before === field.id) return;
			custom.fields = without(custom.fields, field.id, 'field');
			const at = op.before === null ? custom.fields.length : custom.fields.indexOf(needIn(custom.fields, op.before, 'field'));
			custom.fields.splice(at, 0, field);
			return;
		}
		case 'remove_field':
			return removeField(plan, op.field_id);
		case 'set_field':
			return setField(plan, op);
		case 'add_section':
			custom.sections.push({ text: '', entries: [], ...op.section });
			return;
		case 'update_section':
			Object.assign(needIn(custom.sections, op.section_id, 'section'), op.changes);
			return;
		case 'remove_section':
			custom.sections = without(custom.sections, op.section_id, 'section');
			custom.order = custom.order.filter((id) => id !== op.section_id);
			custom.hidden = custom.hidden.filter((id) => id !== op.section_id);
			return;
		case 'arrange_sections':
			custom.order = [...new Set(op.order)];
			custom.hidden = [...new Set(op.hidden)];
			return;
		case 'add_entry':
			needIn(custom.sections, op.section_id, 'section').entries.push({ ...op.entry });
			return;
		case 'update_entry':
			Object.assign(needIn(needIn(custom.sections, op.section_id, 'section').entries, op.entry_id, 'line'), op.changes);
			return;
		case 'remove_entry': {
			const section = needIn(custom.sections, op.section_id, 'section');
			section.entries = without(section.entries, op.entry_id, 'line');
		}
	}
}
const usersOf = (plan: Plan, kind: OwnKind) =>
	[...plan.days.flatMap((d) => d.items), ...plan.shortlist].filter((entry) => ownKind(plan, entry) === kind);

/** Never takes a value away. A field that still has one stays, and is not offered any more. */
function removeField(plan: Plan, id: string): void {
	const field = needIn(plan.custom.fields, id, 'field');
	if (isUsed(plan, id)) field.removed = true;
	else plan.custom.fields = without(plan.custom.fields, id, 'field');
}
function setField(plan: Plan, op: Extract<Operation, { type: 'set_field' }>): void {
	const field = needIn(plan.custom.fields, op.field_id, 'field');
	const entry = op.item_id !== undefined ? needItem(plan, op.item_id).item : op.option_id !== undefined ? needIn(plan.shortlist, op.option_id, 'shortlist entry') : undefined;
	const values: Record<string, Value> = { ...(entry ? entry.fields : plan.custom.values) };
	if (op.value === null) delete values[field.id];
	else values[field.id] = op.value;
	if (!entry) plan.custom.values = values;
	else if (Object.keys(values).length) entry.fields = values;
	else delete entry.fields;
	// The last value of a removed field takes the field with it.
	if (field.removed && !isUsed(plan, field.id)) plan.custom.fields = without(plan.custom.fields, field.id, 'field');
}
function needIn<T extends { id: string }>(all: T[], id: string, what: string): T {
	return all.find((entry) => entry.id === id) ?? refuse(`This ${what} is not in the trip any more.`);
}
function without<T extends { id: string }>(all: T[], id: string, what: string): T[] {
	const gone = needIn(all, id, what);
	return all.filter((entry) => entry !== gone);
}

/** The rules that hold for every stored plan, whoever changed it. */
export function checkPlan(plan: Plan): void {
	if (!plan.title.trim()) refuse('The trip needs a name.');
	if (!isZone(plan.timezone)) refuse('This time zone is not known.');
	if (!isCurrency(plan.currency)) refuse('A currency has three letters, such as EUR.');
	if (plan.days.length > MAX_DAYS) refuse(`A trip has at most ${MAX_DAYS} days.`);
	const ids = [
		...plan.days.flatMap((d) => [d.id, ...d.items.map((i) => i.id)]),
		...[plan.sources, plan.windows, plan.questions, plan.shortlist].flatMap((all) => all.map((entry) => entry.id))
	];
	if (new Set(ids).size !== ids.length) refuse('Two parts of the trip have the same ID.');
	if (plan.length && (plan.length.min < 1 || plan.length.max < plan.length.min || plan.length.max > MAX_DAYS))
		refuse('Give the length in days, with the shorter one first.');
	for (const { from, to } of plan.windows)
		if (!isPartial(from) || !isPartial(to) || !isOrdered(from, to)) refuse('A possible time ends before it starts.');
	if (plan.questions.some((q) => !q.text.trim())) refuse('A question needs a text.');
	for (const option of plan.shortlist) {
		if (!option.title.trim()) refuse('An entry of the shortlist needs a name or a link.');
		if (!isCurrency(option.currency)) refuse('A currency has three letters, such as EUR.');
		if (option.state === 'quoted' && !option.url) refuse('Quoted needs the link where the price was.');
	}
	checkCustom(plan);
	const sources = new Set(plan.sources.map((s) => s.id));
	if (plan.sources.some((s) => !s.title.trim())) refuse('A source needs a name.');
	for (const day of plan.days) {
		if (day.date !== null && !isDate(day.date)) refuse('A day has a date that does not exist.');
		for (const item of day.items) checkItem(plan, day, item, sources);
	}
}

function checkCustom(plan: Plan): void {
	const { kinds, fields, sections } = plan.custom;
	for (const all of [kinds, fields, sections, ...sections.map((s) => s.entries)])
		if (new Set(all.map((e) => e.id)).size !== all.length) refuse('Two parts of the trip have the same ID.');
	if (kinds.length > 50 || fields.length > 200 || sections.length > 30 || sections.some((s) => s.entries.length > 1000)) refuse('The trip has too many own parts.');
	if (kinds.some((k) => !k.name.trim())) refuse('A kind needs a name.');
	if (sections.some((s) => !s.title.trim())) refuse('A section needs a name.');
	if (sections.some((s) => s.entries.some((e) => !e.text.trim()))) refuse('A line needs a text.');
	for (const field of fields) {
		if (!field.name.trim()) refuse('A field needs a name.');
		if (field.type === 'choice' && !field.removed && !field.choices.length) refuse('A choice needs at least one entry to choose.');
	}
	const known = new Map(fields.map((f) => [f.id, f]));
	for (const { fields: values = {} } of holders(plan))
		for (const [id, value] of Object.entries(values)) {
			const field = known.get(id) ?? refuse('This field is not in the trip any more.');
			if (!fits(field, value)) refuse('A value does not fit its field.');
		}
	const kindIds = new Set(kinds.map((k) => k.id));
	for (const { custom_kind: id } of [...plan.days.flatMap((d) => d.items), ...plan.shortlist])
		if (id !== undefined && !kindIds.has(id)) refuse('This kind is not in the trip any more.');
}

function checkItem(plan: Plan, day: Day, item: Item, sources: Set<string>): void {
	if (!item.title.trim() && !item.place_id) refuse('An item needs a name or a place.');
	if (!isCurrency(item.currency)) refuse('A currency has three letters, such as EUR.');
	for (const zone of [item.timezone, item.end_timezone])
		if (zone !== null && !isZone(zone)) refuse('This time zone is not known.');
	if (item.source_ids.some((id) => !sources.has(id))) refuse('An item names a source that the trip does not have.');
	if (NEEDS_SOURCE.includes(item.state) && !item.source_ids.length)
		refuse('Quoted and confirmed need a source, such as the booking email.');
	if (item.kind === 'stay' && item.end_days < 0) refuse('A stay cannot end before it starts.');
	if (item.alternative_to !== null) {
		const main = day.items.find((i) => i.id === item.alternative_to);
		if (!main || main.alternative_to !== null)
			refuse('An alternative needs an item of the same day that it could replace.');
	}
	if (item.time && item.end_time) {
		// Any date shows the order. The real one matters only when a clock changes in between.
		const start = day.date ?? '2001-01-01';
		const zone = item.timezone ?? plan.timezone;
		const from = moment(start, item.time, zone);
		const to = moment(addDays(start, item.end_days), item.end_time, item.end_timezone ?? zone);
		if (to < from) refuse('The end is before the start. Check the times, the days and the time zones.');
	}
}

/** Applies all operations to a copy, or throws and changes nothing. */
export function applyOperations(plan: Plan, operations: Operation[]): Plan {
	const next = structuredClone(plan);
	for (const operation of operations) applyOne(next, operation);
	checkPlan(next);
	return next;
}
