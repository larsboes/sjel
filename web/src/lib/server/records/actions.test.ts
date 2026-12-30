import { ZONE } from '#lib/overview-time.js';
import { localTime } from '#lib/trips/time.js';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import type { Database } from 'bun:sqlite';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { bundle, decisions, stack, stars } from '../../../../test/fixtures.js';
import { connections } from '#lib/explore/relations.js';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { life, technology } from '../explore/data.js';
import { linkable } from '../life/views.js';
import { commitments } from '../life/commitments.js';
import { finance } from '../finance/migrations.js';
import { preparation } from '../trips/preparation.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { rooms } from '../rooms/migrations.js';
import { trips } from '../trips/migrations.js';
import { createTrip, readTrip } from '../trips/service.js';
import { act, ACTIONS, type ActionName, type Answer } from './actions.js';
import { createRecord, undoChange } from './edit.js';
import { FIELDS, KINDS, type RecordKind } from './fields.js';
import { importBundle, parseBundle } from './import.js';
import { records } from './migrations.js';
import { model, offered } from './model.js';
import { readShared } from './store.js';

const ME = 'me@example.com';
const id = (n: number) => `${String(n).repeat(8)}-0000-4000-8000-000000000000`;
let db: Database, folder: string, snapshots: SnapshotStore, trip: string;
const context = (people = false) => ({ db, login: ME, people, graph: () => life(db, snapshots, people) });
const run = (name: string, input: object, people = false) => act(context(people), name, { ...input, preview: false });
const preview = (name: string, input: object, people = false) => act(context(people), name, { ...input, preview: true });
/** Everything that a write could touch. */
const dump = () => JSON.stringify([...KINDS, 'record_changes', 'explore_changes', 'trip_plans'].map((table) => db.query(`select * from ${table}`).all()));
const revision = (kind: RecordKind, record: string) => readShared(db, kind, record)!.revision;
function refused(status: number, work: () => unknown): string {
	const before = dump();
	let error: unknown;
	try {
		work();
	} catch (caught) {
		error = caught;
	}
	expect(error).toBeInstanceOf(RequestError);
	expect((error as RequestError).status).toBe(status);
	expect(dump()).toBe(before);
	return (error as Error).message;
}

beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'actions-'));
	snapshots = new SnapshotStore(folder);
	db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms]);
	importBundle(db, parseBundle(bundle()), () => {});
	db.run("update record_owners set owner = 'app'");
	trip = createTrip(db, { title: 'Glass Bay', start: '2030-01-02', end: '2030-01-04', timezone: 'Europe/Berlin', currency: 'EUR' });
	createRecord(db, 'tasks', ME, { id: id(1), name: 'Fold the map', values: { status: 'idea' }, text: '' });
	createRecord(db, 'events', ME, { id: id(2), name: 'Lantern concert', values: {}, text: '' });
	createRecord(db, 'places', ME, { id: id(3), name: 'Glass Pier', values: { city: 'Glass Bay' }, text: '' });
	createRecord(db, 'items', ME, { id: id(4), name: 'Invented hat', values: {}, text: '' });
	createRecord(db, 'outfits', ME, { id: id(5), name: 'Rain', values: { pieces: [id(4)], worn: ['2030-01-01'] }, text: '' });
	createRecord(db, 'goals', ME, { id: id(8), name: 'Swim in a cold lake', values: {}, text: '' });
	createRecord(db, 'people', ME, { id: id(6), name: 'Ada Hidden', values: { company: 'Secret works' }, text: '' });
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});

test('the model has every kind and link that Explore shows, and every kind and field of the records', () => {
	snapshots.put('stack', Buffer.from(JSON.stringify(stack)));
	snapshots.put('stars', Buffer.from(JSON.stringify(stars)));
	snapshots.put('decisions', Buffer.from(JSON.stringify(decisions)));
	const { kinds, links, actions, groups } = model();
	const byId = new Map(kinds.map((k) => [k.id, k]));
	expect(byId.size).toBe(kinds.length);
	for (const { nodes, links: drawn } of [life(db, snapshots, true), technology(snapshots)]) {
		const kindOf = new Map(nodes.map((n) => [n.id, n.kind]));
		for (const kind of kindOf.values()) expect([kind, byId.has(kind)]).toEqual([kind, true]);
		for (const link of drawn) {
			const [from, to] = [kindOf.get(link.from)!, kindOf.get(link.to)!];
			expect([link.relation, from, to, links.some((l) => l.relation === link.relation && l.from.includes(from) && l.to.includes(to))]).toEqual([link.relation, from, to, true]);
		}
	}
	expect(kinds.flatMap((k) => k.records ?? []).sort()).toEqual([...KINDS].sort());
	for (const kind of kinds) {
		expect(groups).toContain(kind.group);
		if (kind.records) expect(kind.fields.map((f) => f.name)).toEqual(Object.keys(FIELDS[kind.records]));
		for (const name of kind.actions) expect(actions.some((a) => a.name === name)).toBe(true);
	}
	for (const link of links) {
		for (const end of [...link.from, ...link.to]) expect([link.relation, end, byId.has(end)]).toEqual([link.relation, end, true]);
		// A field that moved or got another name would leave a link to nothing.
		for (const field of link.fields) {
			const [kind, name] = field.split('.') as [RecordKind, string];
			expect([field, Object.hasOwn(FIELDS[kind], name)]).toEqual([field, true]);
		}
	}
	expect(links.find((l) => l.relation === 'pieces')).toMatchObject({ from: ['outfit'], to: ['gear'], fields: ['outfits.pieces'], explore: true });
	expect(life(db, snapshots).links).toContainEqual(expect.objectContaining({ from: 'outfit:' + id(5), to: 'gear:' + id(4), relation: 'pieces' }));
	expect(links.filter((l) => l.from.includes('scenario')).map((l) => [l.relation, l.explore]))
		.toEqual([['budgeted', false], ['basedOn', false], ['observed', false]]);
	expect(byId.get('task')!.actions).toEqual(['create', 'change', 'finish', 'reopen', 'make-task', 'set-due', 'connect', 'disconnect', 'undo']);
	expect(byId.get('film')!.actions).toEqual(['connect', 'disconnect']);
});

test('a goal can reference an event, its venue and gear without implying attendance', () => {
	const paths = [`/events/${id(2)}`, `/places/${id(3)}`, `/gear/${id(4)}`];
	const links = linkable(db, []).flatMap((g) => g.pages.map((p) => p.href));
	for (const path of paths) expect(links).toContain(path);
	createRecord(db, 'goals', ME, { id: id(7), name: 'Go outside', values: { links: paths }, text: '' });
	for (const [relation, to] of [['venue', 'place:' + id(3)], ['considered', 'trip:' + trip]] as const) {
		run('connect', { id: 'event:' + id(2), revision: 0, values: { relation, to } });
	}
	const graph = life(db, snapshots);
	expect(graph.links.filter((e) => e.from === 'goal:' + id(7) && e.relation === 'reference')).toHaveLength(3);
	expect(graph.links.filter((e) => e.from === 'event:' + id(2)).map((e) => e.relation).sort()).toEqual(['considered', 'venue']);
	const prep = preparation(db, trip, readTrip(db, trip).plan);
	expect(prep.events[0]).toMatchObject({ title: 'Lantern concert', venues: [{ name: 'Glass Pier', href: paths[1] }] });
	expect(graph.nodes.some((n) => n.kind === 'person')).toBe(false);
});

test('a film deadline comes from a linked task and never from the shoot month', () => {
	migrate(db, [finance]);
	snapshots.put('films', Buffer.from(JSON.stringify({ schema_version: 1, generated: '2030-01-01',
		films: [{ id: 'a', title: 'Night lights', month: '2029-01', status: 'Project', points: [] }] })));
	run('change', { kind: 'tasks', id: id(1), revision: revision('tasks', id(1)),
		values: { status: 'open', due: '2030-01-05', project: 'Collection', minutes: '90' } });
	const first = () => commitments(db, snapshots, Date.parse('2030-01-01T10:00Z')).deadlines[0]!;
	expect(first().deliveries).toEqual([]);
	run('connect', { id: 'task:' + id(1), revision: 0, values: { relation: 'delivery', to: 'film:a' } });
	expect(first()).toMatchObject({ due: '2030-01-05', minutes: 90, deliveries: [{ title: 'Night lights' }] });
});

/** One case for each action, on the records above. */
const cases = (): Record<Exclude<ActionName, 'undo'>, object> => ({
	create: { kind: 'goals', id: id(9), values: { name: 'Sail once', area: 'travel', text: 'Soon' } },
	change: { kind: 'items', id: id(4), revision: revision('items', id(4)), values: { name: 'Invented cap', color: 'Teal', weight_g: '80' } },
	'make-task': { id: id(1), revision: revision('tasks', id(1)) },
	finish: { id: id(1), revision: revision('tasks', id(1)) },
	reopen: { id: id(1), revision: revision('tasks', id(1)) },
	'set-due': { id: id(1), revision: revision('tasks', id(1)), values: { due: '2030-03-04' } },
	focus: { id: id(8), revision: revision('goals', id(8)) },
	unfocus: { id: id(8), revision: revision('goals', id(8)) },
	judge: { id: id(2), revision: revision('events', id(2)), values: { verdict: 'maybe', reason: 'Far away' } },
	'save-for-trip': { id: id(3), revision: revision('places', id(3)), values: { trip } },
	'mark-worn': { id: id(5), revision: revision('outfits', id(5)), values: { day: '2030-02-03' } },
	connect: { id: `trip:${trip}`, revision: 0, values: { to: `place:${id(3)}`, relation: 'visit' } },
	disconnect: { id: `trip:${trip}`, revision: 1, values: { to: `place:${id(3)}`, relation: 'visit' } }
});

test('a preview saves nothing and says exactly what the run then changes, and undo takes the run back', () => {
	const today = localTime(Date.now(), ZONE).date;
	const wanted: Record<string, unknown[][]> = {
		create: [['name', null, 'Sail once'], ['text', null, 'Soon'], ['area', null, 'travel']],
		change: [['name', 'Invented hat', 'Invented cap'], ['color', null, 'Teal'], ['weight_g', null, 80]],
		'make-task': [['status', 'idea', 'open']],
		finish: [['status', 'idea', 'done'], ['closed_on', null, today]],
		reopen: [['status', 'done', 'open'], ['closed_on', today, null]],
		'set-due': [['due', null, '2030-03-04']],
		focus: [['focus', null, 'yes']],
		unfocus: [['focus', 'yes', 'no']],
		judge: [['verdict', null, 'maybe'], ['reason', null, 'Far away']],
		'save-for-trip': [['saved_for_trips', null, [trip]]],
		'mark-worn': [['worn', ['2030-01-01'], ['2030-02-03', '2030-01-01']]],
		connect: [['visit', null, `place:${id(3)}`]],
		disconnect: [['visit', `place:${id(3)}`, null]]
	};
	expect(Object.keys(ACTIONS).sort()).toEqual([...Object.keys(wanted), 'undo'].sort());
	const content = () => JSON.stringify([life(db, snapshots, true).links, ...KINDS.map((kind) => db.query(`select id, name, fields, text, links, hash from ${kind} order by id`).all())]);
	for (const name of Object.keys(wanted) as Exclude<ActionName, 'undo'>[]) {
		// These need what another action leaves.
		const first = ({ reopen: 'finish', 'set-due': 'make-task', unfocus: 'focus' } as const)[name as string];
		if (first) run(first, cases()[first]);
		const linked = name === 'disconnect' ? (run('connect', { ...cases().connect, revision: life(db, snapshots).edits[0]!.revision }).revision as number) : 0;
		const input = name === 'disconnect' ? { ...cases()[name], revision: linked } : cases()[name];
		const [before, all] = [content(), dump()];
		const shown = preview(name, input);
		expect([name, dump() === all]).toEqual([name, true]);
		expect(shown.preview).toBe(true);
		expect(shown.changes.flatMap((c) => c.fields.map((f) => [f.name, f.before, f.after]))).toEqual(wanted[name]!);
		expect(shown).not.toContainKey('undo');

		const done = run(name, input);
		expect([name, done.changes]).toEqual([name, shown.changes]);
		expect([name, content() === before]).toEqual([name, false]);
		// The answer holds the request that takes it back. It has a preview too.
		const undo = done.undo!;
		const back = preview(undo.action, undo.body);
		expect(back.changes.flatMap((c) => c.fields.map((f) => [f.name, f.after]))).toEqual(expect.arrayContaining(shown.changes.flatMap((c) => c.fields.map((f) => [f.name, f.before]))));
		act(context(), undo.action, undo.body);
		expect([name, content() === before]).toEqual([name, true]);
		if (first) db.query("update tasks set fields = '{\"status\":\"idea\"}' where id = ?").run(id(1));
	}
});

test('the undo that the app already has takes an action back, also one that changed two records', () => {
	createRecord(db, 'items', ME, { id: id(7), name: 'Invented hook', values: { container: 'Invented hat' }, text: '' });
	const done = run('change', { kind: 'items', id: id(4), revision: revision('items', id(4)), values: { name: 'Hat stand' } });
	expect(done.changes.map((c) => [c.id, c.fields.map((f) => f.after)])).toEqual([[id(4), ['Hat stand']], [id(7), ['[[Hat stand]]']]]);
	expect(done.revision).toBe(revision('items', id(4)));
	expect(undoChange(db, ME, (done.undo!.body as { values: { batch: string } }).values.batch)).toEqual({ undone: 2, kept: 0 });
	expect(readShared(db, 'items', id(7))!.fields.container).toBe('[[Invented hat]]');
});

test('an old revision, a wrong state, an unknown value and a kind of the vault change nothing', () => {
	const old = revision('tasks', id(1));
	run('finish', { id: id(1), revision: old });
	for (const work of [preview, run]) {
		expect(refused(409, () => work('change', { kind: 'tasks', id: id(1), revision: old, values: { priority: 'now' } }))).toContain('changed in the meantime');
		refused(409, () => work('finish', { id: id(1), revision: revision('tasks', id(1)) }));
		refused(409, () => work('make-task', { id: id(1), revision: revision('tasks', id(1)) }));
		refused(422, () => work('finish', { id: id(1) }));
		refused(422, () => work('change', { kind: 'tasks', id: id(1), revision: revision('tasks', id(1)), values: { verdict: 'go' } }));
		refused(422, () => work('change', { kind: 'places', id: id(3), revision: revision('places', id(3)), values: { remove_contact_fields: ['phones'] } }));
		refused(422, () => work('finish', { kind: 'places', id: id(3), revision: revision('places', id(3)) }));
		refused(422, () => work('judge', { id: id(2), revision: revision('events', id(2)), values: {} }));
		refused(422, () => work('judge', { id: id(2), revision: revision('events', id(2)), values: { verdict: 'perhaps' } }));
		refused(422, () => work('change', { id: id(4), values: { color: 'Red' } }));
		refused(404, () => work('explode', {}));
		refused(404, () => work('constructor', {}));
		refused(404, () => work('undo', { values: { batch: 'unknown' } }));
		refused(422, () => work('connect', { id: `trip:${trip}`, revision: 0, values: { to: `gear:${id(4)}`, relation: 'visit' } }));
	}
	db.run("update record_owners set owner = 'vault' where kind = 'items'");
	refused(409, () => preview('change', { kind: 'items', id: id(4), revision: revision('items', id(4)), values: { color: 'Red' } }));
	// Without the wish to save, nothing is saved.
	const before = dump();
	expect(act(context(), 'judge', { id: id(2), revision: revision('events', id(2)), values: { verdict: '' } }).changes).toEqual([]);
	expect(dump()).toBe(before);
});

test('Explore offers what the model allows, never for people, and only while the app owns the kind', () => {
	const offers = offered();
	const names = (kind: string) => offers[kind]?.actions.map((a) => a.name);
	expect(names('task')).toEqual(['finish', 'reopen', 'make-task', 'set-due']);
	expect([names('event'), names('place'), names('goal')]).toEqual([['judge'], ['save-for-trip'], ['focus', 'unfocus']]);
	expect([names('person'), names('pin'), names('trip')]).toEqual([undefined, undefined, undefined]);
	const stateOf = (node: string) => life(db, snapshots, true).nodes.find((n) => n.id === node)?.state;
	expect(stateOf('task:' + id(1))).toEqual({ status: 'idea', due: '' });
	expect(stateOf('event:' + id(2))).toEqual({ verdict: '' });
	expect(stateOf('goal:' + id(8))).toEqual({ status: 'open', focus: 'no' });
	expect(stateOf('place:' + id(3))).toEqual({});
	expect(stateOf('person:' + id(6))).toBeUndefined();
	db.run("update record_owners set owner = 'vault' where kind = 'places'");
	expect(stateOf('place:' + id(3))).toBeUndefined();
});

test('a due day needs an open task, and an empty day takes it away', () => {
	const due = (day?: string) => run('set-due', { id: id(1), revision: revision('tasks', id(1)), values: day === undefined ? {} : { due: day } });
	expect(refused(409, () => due('2030-03-04'))).toContain('Only an open task');
	run('make-task', { id: id(1), revision: revision('tasks', id(1)) });
	refused(422, () => due());
	due('2030-03-04');
	expect(due('').changes[0]!.fields).toEqual([{ name: 'due', label: 'Due', before: '2030-03-04', after: null }]);
});

test('people answer only at their own address, also in a preview, a link and an undo', () => {
	const change = { kind: 'people', id: id(6), revision: revision('people', id(6)), values: { company: 'Open works' } };
	refused(404, () => run('change', change));
	const met = { id: `person:${id(6)}`, revision: 0, values: { to: `place:${id(3)}`, relation: 'meeting' } };
	refused(422, () => preview('connect', met));
	const done = run('change', { ...change, kind: '' }, true);
	expect(done.changes[0]!.fields).toEqual([{ name: 'company', label: 'Company', before: 'Secret works', after: 'Open works' }]);
	const message = refused(404, () => act(context(), 'undo', done.undo!.body));
	expect(message).not.toContain('Secret');
	refused(422, () => run('change', { ...cases().change }, true));
	expect(run('connect', met, true).changes).toMatchObject([{ kind: 'links', name: 'Met here', state: 'created' }]);
	act(context(true), 'undo', done.undo!.body);
	expect(readShared(db, 'people', id(6))!.fields.company).toBe('Secret works');
	// The model names the fields of a person and no person.
	expect(JSON.stringify(model())).not.toMatch(/Ada|Secret|person-1/);
	expect(model().kinds.find((k) => k.id === 'person')).toMatchObject({ address: '/api/records/people/actions' });
	const answer: Answer = preview('create', { kind: 'pins', id: id(8), values: { name: 'Quiet' } });
	expect(answer.changes).toHaveLength(1);
	expect(connections.filter((c) => c.from === 'person' || c.to === 'person')).toHaveLength(3);
});
