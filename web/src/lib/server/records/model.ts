/**
 * The kinds, links and actions behind Atlas. Explore and records supply the live rules.
 * Private snapshots describe links by type here. Their values stay in Finance.
 */
import { connections, relations } from '#lib/explore/relations.js';
import { ACTIONS, offeredFor, type Param, type When } from './actions.js';
import { FIELDS, KINDS, ON_CREATE, type Field, type RecordKind } from './fields.js';

type About = {
	title: string;
	summary: string;
	/** The records behind it: `<kind>` in `/api/records/<kind>`. The others come from plans, scans and snapshots. */
	records?: RecordKind;
};
/** By the kinds of Explore. A test fails when Explore shows a kind without an entry. */
export const ABOUT_KINDS: Record<string, Record<string, About>> = {
	Life: {
		trip: { title: 'Trip', summary: 'A plan with days, stops and a packing list.' },
		event: { title: 'Event', summary: 'Something to go to, with my verdict.', records: 'events' },
		person: { title: 'Person', summary: 'Somebody I know. Shown only when I ask for it.', records: 'people' },
		circle: { title: 'Circle', summary: 'A company, interest or skill that people share.' },
		goal: { title: 'Goal', summary: 'Something that I want.', records: 'goals' },
		pin: { title: 'Pin', summary: 'A picture, line or link on the board.', records: 'pins' },
		task: { title: 'Task', summary: 'Something to do, or an idea.', records: 'tasks' },
		application: { title: 'Application', summary: 'A programme, scholarship or job that I apply for, with its deadline.', records: 'applications' },
		book: { title: 'Book', summary: 'A book that I want to read, or have read.', records: 'books' },
		hours: { title: 'Hours', summary: 'When I work and when I have time, for a weekday or one date.', records: 'hours' }
	},
	Finance: {
		funding: { title: 'Goal funding', summary: 'Open goals with a funding target. The amounts stay out of Explore.' },
		scenario: { title: 'Scenario', summary: 'A dated comparison saved in Investments. Its original inputs and results stay together.' },
		valuation: { title: 'Portfolio value', summary: 'The value of the securities on a broker date.' }
	},
	'Places and films': {
		place: { title: 'Place', summary: 'Somewhere to go, with its position.', records: 'places' },
		city: { title: 'City', summary: 'The city that saved places name.' },
		country: { title: 'Country', summary: 'The country that saved places name.' },
		destination: { title: 'Destination', summary: 'An approximate centre from a title.' },
		film: { title: 'Film', summary: 'A film project on the Mac.' },
		footage: { title: 'Film location', summary: 'A rounded area where a camera was.' }
	},
	Things: {
		recipe: { title: 'Recipe', summary: 'A dish with its ingredients, steps and source.', records: 'recipes' },
		gear: { title: 'Item', summary: 'A thing that I own or want.', records: 'items' },
		outfit: { title: 'Outfit', summary: 'Clothes that go together.', records: 'outfits' },
		room: { title: 'Room', summary: 'Where an item is kept.' },
		flat: { title: 'Flat', summary: 'The scans of one home.' },
		scan: { title: 'Room scan', summary: 'What the phone measured.' }
	},
	Technology: {
		reading: { title: 'Reading', summary: 'A saved tool, paper or article and the reasons for keeping it.', records: 'reading' },
		project: { title: 'Project', summary: 'A repository, or something that I work on, with its next step.', records: 'projects' },
		template: { title: 'Template', summary: 'A starting point that projects are made from, from a list on the Mac.' },
		technology: { title: 'Technology', summary: 'Something that projects are built with, with a verdict.' },
		package: { title: 'Package', summary: 'An installed package with its findings.' },
		mac: { title: 'Device', summary: 'A machine with its own packages.' },
		finding: { title: 'Finding', summary: 'An advisory that the security scan reports.' }
	}
};

export type ModelKind = {
	id: string;
	title: string;
	summary: string;
	group: string;
	records: RecordKind | null;
	fields: ({ name: string } & Field)[];
	/** Additional text values accepted only at creation. */
	onCreate?: string[];
	/** The names of the actions, and the address that takes them. */
	actions: string[];
	address: string;
};
export type ModelLink = {
	relation: string;
	label: string;
	from: string[];
	to: string[];
	/** Who says so: a stored record, the app that worked it out, an inventory of the Mac, or the owner in Explore. */
	source: 'record' | 'found' | 'inventory' | 'confirmed';
	/** The fields that hold it, such as `goals.pins`. */
	fields: string[];
	explore: boolean;
};
export type ModelAction = { name: string; label: string; summary: string; kinds: RecordKind[]; takesFields: boolean; reversible: boolean; when: When; params: ({ name: string } & Param)[] };
export type Model = { schema: 1; groups: string[]; kinds: ModelKind[]; links: ModelLink[]; actions: ModelAction[] };

/** Every link that a field of a record makes to another record. */
const fieldLinks = KINDS.flatMap((kind) =>
	Object.entries(FIELDS[kind]).flatMap(([name, field]) => {
		const to = field.of ?? (field.type === 'shelf' ? 'items' : undefined);
		return to ? [{ kind, name, label: field.label, to }] : [];
	})
);

export function model(): Model {
	const about = Object.entries(ABOUT_KINDS).flatMap(([group, kinds]) => Object.entries(kinds).map(([id, one]) => ({ id, group, ...one })));
	const nodeOf = new Map(about.flatMap(({ id, records }) => (records ? [[records, id] as const] : [])));
	const links: ModelLink[] = [
		{ relation: 'budgeted', label: 'Included goal at save time', from: ['scenario'], to: ['goal'], source: 'record', fields: [], explore: false },
		{ relation: 'basedOn', label: 'Started from broker value', from: ['scenario'], to: ['valuation'], source: 'inventory', fields: [], explore: false },
		{ relation: 'observed', label: 'Compared with a later reading of the same accounts', from: ['scenario'], to: ['valuation'], source: 'found', fields: [], explore: false },
		...Object.entries(relations).map(([relation, rule]) => ({
			relation, label: rule.label, from: [...rule.from], to: [...rule.to], source: rule.source, fields: 'fields' in rule ? [...rule.fields] : [], explore: true
		})),
		...connections.map(({ relation, label, from, to }) => ({ relation, label, from: [from], to: [to], source: 'confirmed' as const, fields: [], explore: true }))
	];
	// Keep field links discoverable even before Explore draws them.
	const drawn = new Set(links.flatMap((l) => l.fields));
	for (const { kind, name, label, to } of fieldLinks)
		if (!drawn.has(`${kind}.${name}`))
			links.push({ relation: name, label, from: [nodeOf.get(kind)!], to: [nodeOf.get(to)!], source: 'record', fields: [`${kind}.${name}`], explore: false });

	const actions = Object.entries(ACTIONS).map(([name, action]): ModelAction => ({
		name, label: action.label, summary: action.summary, kinds: [...action.kinds], takesFields: 'fields' in action, reversible: action.reversible, when: 'when' in action ? action.when : {},
		params: Object.entries(action.params as Record<string, Param>).map(([param, shape]) => ({ name: param, ...shape }))
	}));
	const kinds = about.map(({ id, title, summary, group, records = null }): ModelKind => ({
		id, title, summary, group, records,
		...(records && ON_CREATE[records] ? { onCreate: ON_CREATE[records] } : {}),
		fields: records ? Object.entries(FIELDS[records]).map(([name, field]) => ({ name, ...field })) : [],
		actions: actions
			.filter((a) => (a.kinds.length ? records !== null && a.kinds.includes(records) : connections.some((c) => c.from === id || c.to === id)))
			.map((a) => a.name),
		address: id === 'person' ? '/api/records/people/actions' : '/api/actions'
	}));
	return { schema: 1, groups: Object.keys(ABOUT_KINDS), kinds, links, actions };
}

export type Offered = Record<string, { address: string; records: RecordKind; actions: ModelAction[]; unset: Record<string, string> }>;
/** The part of the model that Explore needs to offer actions for a selected record, by the kinds of Explore. */
export function offered(): Offered {
	const { kinds, actions } = model();
	return Object.fromEntries(
		kinds.flatMap(({ id, records, address, fields }) => {
			const names = new Set(records ? offeredFor(records).map(([name]) => name) : []);
			if (!records || !names.size) return [];
			const unset = Object.fromEntries(fields.flatMap((field) => (field.unset ? [[field.name, field.unset]] : [])));
			return [[id, { address, records, actions: actions.filter((a) => names.has(a.name)), unset }]];
		})
	);
}
