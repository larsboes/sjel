/**
 * What the owner, a page or an agent may do with records, as named actions with typed values. An action only calls
 * changeRecords, createRecord, undoChange or changeLink, so owners, revisions and undo stay in one place.
 */
import type { Database } from 'bun:sqlite';
import type { ExploreData } from '#lib/explore/types.js';
import { connections } from '#lib/explore/relations.js';
import { RequestError } from '../body.js';
import { changeLink, readChange } from '../explore/changes.js';
import type { Fields } from '../gear/items.js';
import { anything, flag, object, optional, record, text } from '../shape.js';
import { canEdit, changeRecords, createRecord, undoChange } from './edit.js';
import { FIELDS, KINDS, ON_CREATE, type FieldType, type RecordKind } from './fields.js';
import { checked, parseKind } from './requests.js';
import { readShared, type SharedRecord } from './store.js';

const refuse = (status: number, message: string): never => {
	throw new RequestError(status, message);
};

export type Param = {
	label: string;
	/** `id` is the ID of a record of the kind `of`, or of a record in Explore, such as `trip:7`. */
	type: FieldType | 'id';
	required?: true;
	choices?: readonly string[];
	/** An empty text takes the value away. */
	clears?: true;
	of?: string;
};
/** The states of a record in which an action makes sense, by field. */
export type When = Record<string, readonly string[]>;
export type Input = { id: string; revision: unknown; values: Record<string, unknown> };
export type Context = {
	db: Database;
	login: string;
	/** Only the address below `/api/records/people` changes people or shows them in a preview. */
	people: boolean;
	/** The records and links of Explore, for the actions that connect two of them. */
	graph: () => ExploreData;
};
/** `undo` is the request that takes the change back. It is ready to send. */
type Done = { batch?: string; link?: number; id?: string; undo: { action: ActionName; body: object } | null };
type Action = {
	label: string;
	summary: string;
	/** Empty for an action on links. */
	kinds: readonly RecordKind[];
	params: Record<string, Param>;
	/** It also takes every field of the kind. */
	fields?: true;
	/** The server refuses the action in any other state, and Explore does not offer it. */
	when?: When;
	reversible: boolean;
	run: (context: Context, kind: RecordKind, input: Input) => Done;
};

const undoOf = (batch: string): Done => ({ batch, undo: batch ? { action: 'undo', body: { values: { batch }, preview: false } } : null });
/** An action that changes the fields of one record. */
const edit =
	(change: (record: SharedRecord, values: Record<string, unknown>, kind: RecordKind) => { values?: Record<string, unknown>; name?: string; text?: string }): Action['run'] =>
	({ db, login }, kind, { id, revision, values }) => {
		const found = readShared(db, kind, id) ?? refuse(404, 'This record does not exist.');
		if (typeof revision !== 'string' || !revision) return refuse(422, 'Give the revision of the record that you saw.');
		return undoOf(changeRecords(db, kind, login, [{ id, revision, ...change(found, values, kind) }]).batch);
	};
const link =
	(active: boolean): Action['run'] =>
	({ db, login, graph }, _, { id, revision = 0, values: { to, relation } }) => {
		const change = readChange({ from: id, to, relation, active, revision });
		const saved = changeLink(db, graph(), login, change);
		return {
			link: saved.revision,
			undo: { action: active ? 'disconnect' : 'connect', body: { id, revision: saved.revision, values: { to, relation }, preview: false } }
		};
	};
/** A field as the pages show it: a record without the field has the value of `unset`. */
const valueOf = (kind: RecordKind, fields: Fields, name: string) => (typeof fields[name] === 'string' && fields[name]) || (FIELDS[kind][name]?.unset ?? '');
/** An edit that only makes sense in some states, and the sentence for the others. */
const only = (when: When, otherwise: string, values: (given: Record<string, unknown>) => Record<string, unknown>) => ({
	when,
	run: edit(({ fields }, given, kind) =>
		Object.entries(when).every(([name, allowed]) => allowed.includes(valueOf(kind, fields, name))) ? { values: values(given) } : refuse(409, otherwise)
	)
});
/** The name and the note are no fields of a record. */
const split = ({ name, text, ...values }: Record<string, unknown>) => {
	for (const value of [name, text]) if (value !== undefined && typeof value !== 'string') refuse(422, 'The name and the note must be texts.');
	return { values, ...(name === undefined ? {} : { name: name as string }), ...(text === undefined ? {} : { text: text as string }) };
};

const ends: Record<string, Param> = {
	to: { label: 'The other record in Explore', type: 'id', required: true },
	relation: { label: 'How they connect', type: 'choice', required: true, choices: [...new Set(connections.map((c) => c.relation))] }
};
const wording: Record<string, Param> = { name: { label: 'Name', type: 'text' }, text: { label: 'Note', type: 'long' } };

export const ACTIONS = {
	create: {
		label: 'Create', summary: 'Adds a record. The sender chooses the ID, so the same request again changes nothing.',
		kinds: KINDS, fields: true, params: { ...wording, name: { ...wording.name!, required: true } }, reversible: true,
		run: ({ db, login }, kind, { id, values }) => {
			const { name = '', text = '', values: fields } = split(values);
			const saved = createRecord(db, kind, login, { id, name, text, values: fields });
			return { ...undoOf(saved.batch), id: saved.id };
		}
	},
	change: {
		label: 'Change', summary: 'Changes the fields that it names. An empty text removes a field.',
		kinds: KINDS, fields: true, params: wording, reversible: true,
		run: edit((_, values) => split(values))
	},
	finish: {
		label: 'Finish', summary: 'Marks a task as done. A repeating task gets its next one.',
		kinds: ['tasks'], params: {}, reversible: true,
		...only({ status: ['idea', 'open', 'doing'] }, 'This task is finished already.', () => ({ status: 'done' }))
	},
	reopen: {
		label: 'Open again', summary: 'Takes a finished or cancelled task back into the list.',
		kinds: ['tasks'], params: {}, reversible: true,
		...only({ status: ['done', 'cancelled'] }, 'This task is not finished.', () => ({ status: 'open' }))
	},
	'make-task': {
		label: 'Make a task', summary: 'Turns an idea into an open task. It keeps its ID.',
		kinds: ['tasks'], params: {}, reversible: true,
		...only({ status: ['idea'] }, 'This is a task already.', () => ({ status: 'open' }))
	},
	'set-due': {
		label: 'Due date', summary: 'Sets the day when a task is due. An empty day takes it away.',
		kinds: ['tasks'], params: { due: { label: 'Due', type: 'date', required: true, clears: true } }, reversible: true,
		...only({ status: ['open', 'doing'] }, 'Only an open task has a due date. Open it again first.', ({ due }) => ({ due }))
	},
	focus: {
		label: 'Put in focus', summary: 'Puts an open goal in focus. Only a few goals can be there.',
		kinds: ['goals'], params: {}, reversible: true,
		...only({ status: ['open'], focus: ['no'] }, 'This goal is in focus already, or it is not open.', () => ({ focus: 'yes' }))
	},
	unfocus: {
		label: 'Take out of focus', summary: 'Takes a goal out of focus. The goal stays open.',
		kinds: ['goals'], params: {}, reversible: true,
		...only({ focus: ['yes'] }, 'This goal is not in focus.', () => ({ focus: 'no' }))
	},
	judge: {
		label: 'Judge', summary: 'Says whether to go to an event. An empty verdict takes the answer back.',
		kinds: ['events'],
		params: { verdict: { label: 'Verdict', type: 'choice', choices: FIELDS.events.verdict!.choices!, required: true }, reason: { label: 'Reason', type: 'long' } },
		reversible: true,
		run: edit((_, values) => ({ values }))
	},
	'save-for-trip': {
		label: 'Save for a trip', summary: 'Adds a place to the places of a trip. The itinerary stays as it is.',
		kinds: ['places'], params: { trip: { label: 'Trip', type: 'id', of: 'trips', required: true } }, reversible: true,
		run: edit((_, { trip }) => ({ values: { save_for_trip: trip } }))
	},
	'mark-worn': {
		label: 'Mark as worn', summary: 'Adds a day to the days when I wore an outfit.',
		kinds: ['outfits'], params: { day: { label: 'Day', type: 'date', required: true } }, reversible: true,
		run: edit(({ fields }, { day }) => ({ values: { worn: [day, ...(Array.isArray(fields.worn) ? fields.worn : [])] } }))
	},
	connect: {
		label: 'Connect', summary: 'Adds a confirmed link between two records in Explore. Its revision is in the edits of Explore, or 0 when they never were connected.',
		kinds: [], params: ends, reversible: true, run: link(true)
	},
	disconnect: {
		label: 'Remove a link', summary: 'Takes a confirmed link away. It needs the revision of the link.',
		kinds: [], params: ends, reversible: true, run: link(false)
	},
	undo: {
		label: 'Undo', summary: 'Takes one change back. A record that changed again since keeps its newer values.',
		kinds: KINDS, params: { batch: { label: 'The batch of the change', type: 'text', required: true } }, reversible: false,
		run: ({ db, login }, _, { values: { batch } }) => {
			undoChange(db, login, batch as string);
			return { undo: null };
		}
	}
} satisfies Record<string, Action>;
export type ActionName = keyof typeof ACTIONS;

/** The actions for one record that need no form of all its fields and can be taken back. Explore offers these. */
export const offeredFor = (kind: RecordKind): [string, Action][] =>
	kind === 'people' ? [] : Object.entries<Action>(ACTIONS).filter(([, action]) => action.reversible && !action.fields && action.kinds.includes(kind));

/**
 * What a page must know about a record to offer its actions: the choices and days that they read or set. Undefined when
 * there is none, or when the vault owns the kind.
 */
export function actionState(db: Database, kind: RecordKind): ((fields: Fields) => Record<string, string>) | undefined {
	const offered = offeredFor(kind);
	if (!offered.length || !canEdit(db, kind)) return undefined;
	const names = new Set(offered.flatMap(([, { when = {}, params }]) => [...Object.keys(when), ...Object.keys(params)]));
	const read = [...names].filter((name) => ['choice', 'date'].includes(FIELDS[kind][name]?.type ?? ''));
	return (fields) => Object.fromEntries(read.map((name) => [name, valueOf(kind, fields, name)]));
}

// --- What a change does, field by field -------------------------------------------------------------

export type Change = {
	/** A kind of record, or `links`. */
	kind: string;
	id: string;
	name: string;
	state: 'created' | 'changed' | 'deleted';
	/** The stored values. Null means that there is none. */
	fields: { name: string; label: string; before: unknown; after: unknown }[];
};
type Row = { name: string; fields: string; text: string; links: string };
const LABELS: Record<string, string> = { name: 'Name', text: 'Note', saved_for_trips: 'Saved for trips' };

/** Everything in a row that a person would call its content. */
function contentOf(row: Row | null): Fields {
	if (!row) return {};
	const trips = (JSON.parse(row.links) as { in: string; id?: string }[]).filter((l) => l.in === 'trips').map((l) => l.id);
	return { name: row.name, ...(row.text ? { text: row.text } : {}), ...(JSON.parse(row.fields) as Fields), ...(trips.length ? { saved_for_trips: trips } : {}) };
}
const newest = (db: Database, table: 'record_changes' | 'explore_changes', key: string) =>
	db.query<{ n: number }, []>(`select coalesce(max(${key}), 0) as n from ${table}`).get()!.n;

/** Reads what was written after a mark. So it says what happened, not what an action intended. */
function changesSince(db: Database, mark: { records: number; links: number }): Change[] {
	const seen = new Set<string>();
	const out: Change[] = [];
	const written = db
		.query<{ kind: RecordKind; record_id: string; before: string | null }, [number]>('select kind, record_id, before from record_changes where id > ? order by id')
		.all(mark.records);
	for (const { kind, record_id: id, before } of written) {
		if (seen.has(`${kind}:${id}`)) continue;
		seen.add(`${kind}:${id}`);
		const old = before === null ? null : (JSON.parse(before) as Row);
		// The kind comes from the table and was one of KINDS when it was written.
		const now = db.query<Row, [string]>(`select name, fields, text, links from ${parseKind(kind)} where id = ?`).get(id);
		const [was, is] = [contentOf(old), contentOf(now)];
		out.push({
			kind, id, name: (now ?? old)?.name ?? '', state: !old ? 'created' : !now ? 'deleted' : 'changed',
			fields: [...new Set([...Object.keys(was), ...Object.keys(is)])]
				.filter((name) => JSON.stringify(was[name]) !== JSON.stringify(is[name]))
				.map((name) => ({ name, label: FIELDS[kind][name]?.label ?? LABELS[name] ?? name, before: was[name] ?? null, after: is[name] ?? null }))
		});
	}
	for (const { source, target, relation, active } of db
		.query<{ source: string; target: string; relation: string; active: number }, [number]>('select source, target, relation, active from explore_changes where revision > ? order by revision')
		.all(mark.links)) {
		const label = connections.find((c) => c.relation === relation && source.startsWith(c.from + ':') && target.startsWith(c.to + ':'))?.label ?? relation;
		out.push({ kind: 'links', id: source, name: label, state: active ? 'created' : 'deleted', fields: [{ name: relation, label, before: active ? null : target, after: active ? target : null }] });
	}
	return out;
}

// --- Running ----------------------------------------------------------------------------------------

export type Answer = {
	action: string;
	preview: boolean;
	changes: Change[];
	/** Only after a run: the revision to use for the next change, and the request that takes this one back. */
	revision?: string | number;
	undo?: Done['undo'];
};
/** Leaves the transaction, so the database takes the change back. */
class Preview extends Error {
	constructor(readonly answer: Answer) {
		super();
	}
}

const body = checked(
	object({ kind: optional(text, ''), id: optional(text, ''), revision: optional(anything, undefined), values: optional(record(anything), {}), preview: optional(flag, true) })
);

function kindOf(action: Action, name: string, people: boolean, asked: string): RecordKind {
	const kinds = action.kinds.filter((kind) => (kind === 'people') === people);
	if (asked === 'people' && !people) return refuse(404, 'Actions on people have their own address: /api/records/people/actions.');
	if (!asked && kinds.length === 1) return kinds[0]!;
	if (!asked) return refuse(422, 'Give the kind of the record.');
	const kind = parseKind(asked);
	return kinds.includes(kind) ? kind : refuse(422, `“${name}” is no action for ${kind}.`);
}
function checkValues(action: Action, kind: RecordKind | null, values: Record<string, unknown>): void {
	for (const [name, { label, required, choices, clears }] of Object.entries(action.params))
		// An empty text is a value where it is one of the choices, such as no verdict, or takes the value away.
		if (required && (typeof values[name] !== 'string' || (!values[name] && !clears && !choices?.includes('')))) refuse(422, `Give a value for ${name}: ${label}.`);
	for (const name of Object.keys(values)) {
		if (action === ACTIONS.create && kind && ON_CREATE[kind]?.includes(name)) continue;
		if (!Object.hasOwn(action.params, name) && !(action.fields && kind && Object.hasOwn(FIELDS[kind], name))) refuse(422, `This action takes no value “${name}”.`);
	}
}

/**
 * Runs an action, or shows what it would do. A preview makes the real change and takes it back before anybody can see
 * it, so it cannot promise something else than the run does. Without `preview: false` nothing is saved.
 */
export function act(context: Context, name: string, input: unknown): Answer {
	if (!Object.hasOwn(ACTIONS, name)) refuse(404, 'There is no such action.');
	const action: Action = ACTIONS[name as ActionName];
	const { kind: asked, preview, ...rest } = body(input);
	const { db, people } = context;
	let kind: RecordKind | null = null;
	if (name === 'undo') {
		// A batch of the other side does not exist here, so nobody learns from it.
		const batch = String(rest.values.batch ?? '');
		const kinds = db.query<{ kind: string }, [string]>('select distinct kind from record_changes where batch = ?').all(batch);
		if (kinds.some((k) => (k.kind === 'people') !== people)) refuse(404, 'This change does not exist.');
	} else if (action.kinds.length) kind = kindOf(action, name, people, asked);
	checkValues(action, kind, rest.values);
	try {
		return db
			.transaction((): Answer => {
				const mark = { records: newest(db, 'record_changes', 'id'), links: newest(db, 'explore_changes', 'revision') };
				// Only an action on links or on a batch has no kind, and it does not read it.
				const done = action.run(context, kind!, rest);
				const answer: Answer = { action: name, preview, changes: changesSince(db, mark) };
				if (preview) throw new Preview(answer);
				const revision = done.link ?? (kind && readShared(db, kind, done.id ?? rest.id)?.revision);
				return { ...answer, ...(revision ? { revision } : {}), undo: done.undo };
			})
			.immediate();
	} catch (error) {
		if (error instanceof Preview) return error.answer;
		throw error;
	}
}
