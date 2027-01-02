import type { Database } from 'bun:sqlite';
import { RequestError } from '../body.js';
import { notifyChange } from '../events.js';
import { checked } from '../records/requests.js';
import { filled, flag, integer, nullable, object, optional, text, type Of } from '../shape.js';

export const STATES = ['looking', 'planned', 'rejected'] as const;
export type IdeaState = (typeof STATES)[number];
export const MAX_IDEA_BYTES = 32 * 1024;
const MAX_NAME = 80;
const MAX_TEXT = 2000;

const fields = object({
	name: filled,
	state: text,
	/** The key of a theme of `finance themes`, or an empty text. */
	theme: optional(text, ''),
	why: optional(text, ''),
	against: optional(text, ''),
	/** What would prove the idea wrong. Written before the money moves, it is hard to bend later. */
	wrong: optional(text, ''),
	/** The address of a note with the evidence. */
	note: optional(text, '')
});
const parseSave = checked(object({ id: filled, revision: nullable(integer), idea: fields, removed: optional(flag, false) }));
const parseUndo = checked(object({ id: filled, revision: integer }));

export type IdeaContent = Omit<Of<typeof fields>, 'state'> & { state: IdeaState };
export type Idea = IdeaContent & { id: string; revision: number; savedAt: string };
type Row = { revision: number; idea: string; removed: number; content: string; saved_at: string };

const latest = (db: Database, id: string) =>
	db.query<Row, [string]>('select * from finance_idea_versions where idea = ? order by revision desc limit 1').get(id);

/** The newest version of each idea, in the order in which the ideas came. */
export function ideas(db: Database): Idea[] {
	return db.query<Row, []>(
		`select v.* from finance_idea_versions v
		 join (select idea, min(revision) as first, max(revision) as last from finance_idea_versions group by idea) i on i.last = v.revision
		 where v.removed = 0 order by i.first`
	).all().map((row) => ({ ...(JSON.parse(row.content) as IdeaContent), id: row.idea, revision: row.revision, savedAt: row.saved_at }));
}

function check(idea: Of<typeof fields>): IdeaContent {
	const clean = Object.fromEntries(Object.entries(idea).map(([key, value]) => [key, value.trim()])) as typeof idea;
	if (!STATES.includes(clean.state as IdeaState)) throw new RequestError(422, `The state must be one of ${STATES.join(', ')}.`);
	if (clean.name.length > MAX_NAME) throw new RequestError(422, `Use a name of at most ${MAX_NAME} characters.`);
	if (Object.values(clean).some((value) => value.length > MAX_TEXT)) throw new RequestError(422, `Use at most ${MAX_TEXT} characters in one field.`);
	// A link in a page opens with a tap, so a script must not hide behind it.
	if (clean.note && !/^(https|obsidian):\/\//.test(clean.note)) throw new RequestError(422, 'The link must start with https:// or obsidian://.');
	return clean as IdeaContent;
}

function write(db: Database, login: string, id: string, content: object, removed: boolean): number {
	const { lastInsertRowid } = db.query('insert into finance_idea_versions (idea, removed, content, saved_at, login) values (?, ?, ?, ?, ?)')
		.run(id, Number(removed), JSON.stringify(content), new Date().toISOString(), login);
	return Number(lastInsertRowid);
}

export function saveIdea(db: Database, login: string, value: unknown): { revision: number } {
	const { id, revision, idea, removed } = parseSave(value);
	if (!/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id)) throw new RequestError(422, 'The id must be a UUID.');
	const content = check(idea);
	const saved = db.transaction(() => {
		const before = latest(db, id);
		const old = before && (JSON.parse(before.content) as object);
		// A field that this version of the app does not know stays.
		const next = { ...old, ...content };
		if (before && !!before.removed === removed && JSON.stringify(old) === JSON.stringify(next)) return { revision: before.revision };
		if ((before?.revision ?? null) !== revision) throw new RequestError(409, 'Another device changed this idea. Look at it again.');
		return { revision: write(db, login, id, next, removed) };
	}).immediate();
	notifyChange('records', 'ideas');
	return saved;
}

/** Puts the version before this one back, as a new version. */
export function undoIdea(db: Database, login: string, value: unknown): { revision: number } {
	const { id, revision } = parseUndo(value);
	const undone = db.transaction(() => {
		const now = latest(db, id);
		if (!now) throw new RequestError(404, 'There is no such idea.');
		if (now.revision !== revision) throw new RequestError(409, 'Another device changed this idea. Look at it again.');
		const before = db.query<Row, [string, number]>('select * from finance_idea_versions where idea = ? and revision < ? order by revision desc limit 1').get(id, revision);
		return { revision: write(db, login, id, JSON.parse((before ?? now).content) as object, before ? !!before.removed : true) };
	}).immediate();
	notifyChange('records', 'ideas');
	return undone;
}
