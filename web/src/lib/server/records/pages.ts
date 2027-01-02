/** What the list and the page of a place, a person or an event show. Another kind needs only a line in VIEWS. */
import type { Database } from 'bun:sqlite';
import { plain, type RecordRow } from '#lib/records/list.js';
import { asText, linkTarget, type Fields } from '../gear/items.js';
import { shown } from './edit.js';
import { FIELDS, type Field, type RecordKind } from './fields.js';
import { readAllShared, type SharedRecord } from './store.js';

export type View = {
	title: string;
	/** One record, in a sentence. */
	one: string;
	/** The fields under the name in the list. */
	detail: string[];
	/** The field of the menu above the list. */
	filter: { field: string; all: string };
	/** The orders by a date: the newest first, and with `oldest` also the other way round. */
	recent?: { field: string; label?: string; oldest?: string; /** The name of the order that starts with today, and the field of the last day. */ next?: string; end?: string };
	/** One more choice in that menu, for a question that no single value answers. */
	pick?: { label: string; has: (value: (field: string) => string) => boolean };
};
/** The states in which I still do something for an application. */
export const OPEN_APPLICATION = ['idea', 'drafting'];
export const VIEWS = {
	recipes: {
		title: 'Recipes',
		one: 'recipe',
		detail: ['category', 'servings', 'source'],
		filter: { field: 'category', all: 'All categories' }
	},
	people: {
		title: 'People',
		one: 'person',
		detail: ['role', 'company', 'relation'],
		filter: { field: 'relation', all: 'Everyone' },
		recent: { field: 'last_contact', label: 'Last contact', oldest: 'Longest without contact' },
		pick: { label: 'Without relation or summary', has: (value) => !value('relation') || !value('summary') }
	},
	places: {
		title: 'Places',
		one: 'place',
		detail: ['kind', 'neighborhood', 'city'],
		filter: { field: 'city', all: 'All cities' },
		pick: { label: 'Still to visit', has: (value) => value('status') !== 'visited' }
	},
	events: {
		title: 'Events',
		one: 'event',
		detail: ['verdict', 'venue', 'city'],
		filter: { field: 'verdict', all: 'Every verdict' },
		recent: { field: 'day', next: 'Coming first', end: 'end_day' }
	},
	applications: {
		title: 'Applications',
		one: 'application',
		detail: ['status', 'kind', 'provider'],
		filter: { field: 'status', all: 'Every state' },
		recent: { field: 'deadline', next: 'Next deadline first' },
		pick: { label: 'Still open', has: (value) => OPEN_APPLICATION.includes(value('status')) }
	},
	books: {
		title: 'Books',
		one: 'book',
		detail: ['status', 'author'],
		filter: { field: 'status', all: 'Every state' },
		recent: { field: 'finished', label: 'Finished last' }
	}
} satisfies Partial<Record<RecordKind, View>>;
export type Listed = keyof typeof VIEWS;

const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
const valueOf = (kind: Listed, record: SharedRecord, name: string) => shown(FIELDS[kind][name]!, record.fields[name]);

export const recordRows = (db: Database, kind: Listed): RecordRow[] => {
	const view: View = VIEWS[kind];
	const names = Object.keys(FIELDS[kind]);
	return readAllShared(db, kind).map((r) => ({
		id: r.id,
		name: r.name,
		detail: view.detail.map((name) => (FIELDS[kind][name]!.type === 'choice' ? upper(valueOf(kind, r, name)) : valueOf(kind, r, name))).filter(Boolean).join(' · '),
		group: valueOf(kind, r, view.filter.field),
		picked: !!view.pick?.has((name) => valueOf(kind, r, name)),
		date: view.recent ? valueOf(kind, r, view.recent.field) : '',
		until: view.recent?.end ? valueOf(kind, r, view.recent.end) : '',
		words: [...new Set(plain([r.name, r.text, ...names.map((name) => valueOf(kind, r, name))].join('\n')).split(/\s+/))].join('\n')
	}));
};

/** The fields of a form with their present values. A list has one entry in each line. */
export function formOf(kind: RecordKind, fields: Fields = {}, only?: string[]) {
	return Object.entries(FIELDS[kind])
		.filter(([name]) => !only || only.includes(name))
		.map(([name, field]) => ({ name, ...field, value: formValue(field, fields[name]) }));
}
export type FormField = ReturnType<typeof formOf>[number];
function formValue(field: Field, value: unknown): string {
	const text = shown(field, value);
	return ['words', 'list', 'days'].includes(field.type) ? (JSON.parse(text) as string[]).join('\n') : text;
}

/** Every value of a record as text, also the ones without a form. */
export const storedFields = (fields: Fields) =>
	Object.entries(fields).map(([name, value]) => ({
		name,
		value: Array.isArray(value) ? value.map((v) => linkTarget(v) || JSON.stringify(v)).join(', ') : value !== null && typeof value === 'object' ? JSON.stringify(value) : linkTarget(value) || asText(value)
	}));

/** Only the open action can link a recipe to a page or picture in the vault. */
export function recipeSources(text: string) {
	const sources = new Map<string, string>();
	for (const match of text.matchAll(/\[([^\]\n]+)\]\((obsidian:\/\/open\?[^\s)]+)\)/g)) {
		const url = new URL(match[2]!);
		const path = url.searchParams.get('file');
		if (!url.searchParams.get('vault') || !path || path.split('/').some((part) => !part || part.startsWith('.'))) continue;
		if ([...url.searchParams.keys()].some((key) => key !== 'file' && key !== 'vault')) continue;
		sources.set(url.href, match[1]!);
	}
	return Array.from(sources, ([href, label]) => ({ href, label }));
}
