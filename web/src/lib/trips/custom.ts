/**
 * What the owner adds to a trip: fields, kinds and sections. A kind only gives a name and an icon. What it does
 * comes from the built-in kind that it is like, and that one stays in `kind`. So no rule needs to know an own
 * kind, and the release before this one shows the entry as the built-in kind.
 */
import type { Kind, Item, Option, OptionKind, Plan } from './model.js';
import { KIND_LABELS, OPTION_LABELS } from './model.js';
import { formatRange, isDate } from './time.js';

export const FIELD_TYPES = ['text', 'number', 'link', 'date', 'checkbox', 'choice'] as const;
export type FieldType = (typeof FIELD_TYPES)[number];
export const TYPE_LABELS: Record<FieldType, string> = { text: 'Text', number: 'Number', link: 'Link', date: 'Date', checkbox: 'Checkbox', choice: 'Choice' };

/** What an own kind does. The texts say it by its effect. */
export const LIKE_LABELS: Record<Kind, string> = {
	activity: 'Takes time and can cost something',
	stay: 'Covers nights',
	transport: 'Goes from one place to another',
	note: 'Only a note, without time and price'
};
/** The kind in the shortlist for each of them. */
export const OPTION_LIKE: Record<Kind, OptionKind> = { activity: 'activity', stay: 'stay', transport: 'train', note: 'activity' };
export const ITEM_KIND: Record<Exclude<OptionKind, 'route'>, Kind> = { flight: 'transport', train: 'transport', stay: 'stay', activity: 'activity' };

export const KIND_ICONS = ['star', 'food', 'coffee', 'shop', 'ticket', 'walk', 'bike', 'car', 'boat', 'plane', 'tent', 'swim', 'camera', 'heart'] as const;
export type KindIcon = (typeof KIND_ICONS)[number];

export type OwnKind = {
	id: string;
	name: string;
	icon: KindIcon;
	like: Kind;
	/** Not offered any more. The entries that use it keep it. */
	removed: boolean;
};
/** A field of the trip, of a built-in kind, of `route` or of an own kind. */
export type OwnField = {
	id: string;
	name: string;
	type: FieldType;
	choices: string[];
	on: string;
	/** Not offered any more. Its values stay until the owner clears them. */
	removed: boolean;
};
export type Value = string | number | boolean;
export type Values = Record<string, Value>;

export type Entry = { id: string; text: string; done: boolean };
export type Section = { id: string; type: 'checklist' | 'text'; title: string; text: string; entries: Entry[] };

/** The built-in parts beside the plan, which can be hidden and moved. */
export const PARTS = [
	{ id: 'ideas', label: 'Ideas' },
	{ id: 'packing', label: 'Packing' },
	{ id: 'costs', label: 'Costs' },
	{ id: 'notes', label: 'Notes' }
];

export type Custom = {
	kinds: OwnKind[];
	fields: OwnField[];
	/** Of the trip itself. */
	values: Values;
	sections: Section[];
	/** IDs of parts and sections. One that is not in it comes after them. */
	order: string[];
	hidden: string[];
};
export const blankCustom = (): Custom => ({ kinds: [], fields: [], values: {}, sections: [], order: [], hidden: [] });

/** The own kind of an entry. A release that does not know own kinds can change `kind` alone, and then that one counts. */
export function ownKind(plan: Pick<Plan, 'custom'>, of: Pick<Item, 'kind' | 'custom_kind'> | Pick<Option, 'kind' | 'custom_kind'>): OwnKind | undefined {
	const own = of.custom_kind === undefined ? undefined : plan.custom.kinds.find((k) => k.id === of.custom_kind);
	if (!own) return undefined;
	const kind = of.kind === 'flight' || of.kind === 'train' ? 'transport' : of.kind;
	// A note in the shortlist is stored as an activity.
	return kind === own.like || (own.like === 'note' && kind === 'activity') ? own : undefined;
}
export const itemKindName = (plan: Pick<Plan, 'custom'>, item: Item) => ownKind(plan, item)?.name ?? KIND_LABELS[item.kind];
export const optionKindName = (plan: Pick<Plan, 'custom'>, option: Option) => ownKind(plan, option)?.name ?? { flight: 'Flight', train: 'Train', stay: 'Stay', activity: 'Activity', route: 'Route' }[option.kind];

/** The tabs of the shortlist: the built-in kinds, then the own ones. A removed one stays while an entry has it. */
export function shortlistKinds(plan: Pick<Plan, 'custom' | 'shortlist'>): { id: string; label: string; own?: OwnKind; options: Option[] }[] {
	const of = (id: string) => plan.shortlist.filter((o) => (ownKind(plan, o)?.id ?? o.kind) === id);
	return [
		...Object.entries(OPTION_LABELS).map(([id, label]) => ({ id, label, options: of(id) })),
		...plan.custom.kinds.map((own) => ({ id: own.id, label: own.name, own, options: of(own.id) })).filter((k) => !k.own.removed || k.options.length)
	];
}

/** Where the fields of an entry belong. A flight, a train and a transport item have the same ones. */
export function fieldsPlace(plan: Pick<Plan, 'custom'>, of: Item | Option): string {
	return ownKind(plan, of)?.id ?? (of.kind === 'flight' || of.kind === 'train' ? 'transport' : of.kind);
}
/** The fields that are offered, and the values that no offered field shows, such as those of a removed one. */
export function fieldsFor(custom: Custom, place: string, values: Values = {}): { fields: OwnField[]; unused: OwnField[] } {
	const fields = custom.fields.filter((f) => f.on === place && !f.removed);
	return { fields, unused: custom.fields.filter((f) => Object.hasOwn(values, f.id) && !fields.includes(f)) };
}

export function valueText(field: OwnField, value: Value | undefined): string {
	if (value === undefined) return '';
	if (typeof value === 'boolean') return value ? 'Yes' : 'No';
	return field.type === 'date' && isDate(value) ? formatRange(value, value) : String(value);
}
/** A value must have the type of its field. A choice that was taken out of the list stays valid. */
export function fits({ type }: Pick<OwnField, 'type'>, value: Value): boolean {
	if (type === 'number') return typeof value === 'number' && Number.isFinite(value);
	if (type === 'checkbox') return typeof value === 'boolean';
	if (typeof value !== 'string' || !value) return false;
	if (type === 'date') return isDate(value);
	return type !== 'link' || ['http:', 'https:'].includes(URL.parse(value)?.protocol ?? '');
}
/** What someone typed, as a value of the field. Null clears it. */
export function readValue(field: OwnField, typed: string): Value | null {
	const text = typed.trim();
	if (!text) return null;
	if (field.type === 'number') {
		const number = /^-?\d+([.,]\d+)?$/.test(text) ? Number(text.replace(',', '.')) : NaN;
		if (Number.isNaN(number)) throw new Error('Write a number, such as 12.5.');
		return number;
	}
	const value = field.type === 'link' && !/^https?:\/\//.test(text) ? `https://${text}` : text;
	if (!fits(field, value)) throw new Error(field.type === 'link' ? 'This is not a link.' : 'This is not a date.');
	return value;
}

/** All parts beside the plan in the order of the owner, with the ones that were never moved at the end. */
export function partsOf(custom: Custom): { id: string; label: string; hidden: boolean; section?: Section }[] {
	const all = [...PARTS.map((p) => ({ ...p, section: undefined })), ...custom.sections.map((s) => ({ id: s.id, label: s.title, section: s }))];
	const at = (id: string) => (custom.order.includes(id) ? custom.order.indexOf(id) : Infinity);
	return all.map((p, i) => ({ ...p, i, hidden: custom.hidden.includes(p.id) })).sort((a, b) => (at(a.id) === at(b.id) ? a.i - b.i : at(a.id) - at(b.id))).map(({ i: _, ...p }) => p);
}

/** Every place that holds values of own fields. */
export const holders = (plan: Plan): { fields?: Values }[] => [{ fields: plan.custom.values }, ...plan.days.flatMap((d) => d.items), ...plan.shortlist];
export const isUsed = (plan: Plan, field: string) => holders(plan).some((h) => h.fields && Object.hasOwn(h.fields, field));

/** A row for each own field that one of these has, for a comparison. */
export function fieldRows(custom: Custom, of: { fields?: Values }[]): { label: string; values: string[] }[] {
	return custom.fields
		.filter((f) => of.some((o) => o.fields && Object.hasOwn(o.fields, f.id)))
		.map((f) => ({ label: f.name, values: of.map((o) => valueText(f, o.fields?.[f.id])) }));
}
