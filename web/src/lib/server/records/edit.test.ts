import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, setSystemTime, test } from 'bun:test';
import { bundle } from '../../../../test/fixtures.js';
import { blankItem } from '../../trips/model.js';
import { RequestError } from '../body.js';
import { migrate, openDatabase } from '../database.js';
import { changePacking, changeTrip, createTrip, deleteTrip, readTrip, tripsWithPlace, undeleteTrip } from '../trips/service.js';
import { trips } from '../trips/migrations.js';
import { changeRecords, createRecord, deleteRecord, saveHours, undoChange, type Edit } from './edit.js';
import { isNoteKind, KINDS, type RecordKind } from './fields.js';
import { importBundle, parseBundle } from './import.js';
import { records } from './migrations.js';
import { moveRecords, parseRecordMove, recordReport } from './owner.js';
import { PICKED, recordList, type Order } from '#lib/records/list.js';
import { formOf, recordRows } from './pages.js';
import { changeCursor, changesSince, readAllShared, readShared, stateOf } from './store.js';

const ME = 'me@example.com';
const ID = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips]);
	importBundle(db, parseBundle(bundle()), () => {});
	db.run("update record_owners set owner = 'app'");
});
afterEach(() => void setSystemTime());
const dump = () => [...KINDS.map((kind) => db.query(`select * from ${kind} order by id`).all()), db.query('select * from record_changes').all()];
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
	expect(dump()).toEqual(before);
	return (error as Error).message;
}
const add = (kind: RecordKind, name: string, values: Record<string, unknown> = {}, id = ID, text = '') => createRecord(db, kind, ME, { id, name, values, text });
const change = (kind: RecordKind, id: string, edit: Omit<Edit, 'id' | 'revision'>) =>
	changeRecords(db, kind, ME, [{ id, revision: readShared(db, kind, id)!.revision, ...edit }]);
const remove = (kind: RecordKind, id: string) => deleteRecord(db, kind, ME, id, readShared(db, kind, id)!.revision);

test('a new record can be sent twice, changed, deleted and brought back', () => {
	// Hours need a day and Reading needs a link. Both have dedicated create, edit and undo tests.
	for (const kind of KINDS.filter((k) => k !== 'hours' && k !== 'reading')) {
		const field = kind === 'goals' || kind === 'pins' ? 'why' : 'summary';
		const before = readAllShared(db, kind);
		const first = add(kind, 'Lighthouse', { [field]: 'Tall' }, ID, 'Bright');
		expect(add(kind, 'Lighthouse', { [field]: 'Tall' }, ID, 'Bright')).toEqual({ ...first, batch: '' });
		refused(409, () => add(kind, 'Lighthouse', { [field]: 'Other' }, ID));
		if (isNoteKind(kind)) refused(409, () => add(kind, 'LIGHTHOUSE', {}, OTHER));
		const made = readShared(db, kind, ID)!;
		expect(made).toEqual({ id: ID, name: 'Lighthouse', revision: first.revision, fields: { [field]: 'Tall' }, text: 'Bright' });
		change(kind, ID, { name: 'Harbour light', text: 'Dim', values: { [field]: '' } });
		expect(readShared(db, kind, ID)).toMatchObject({ name: 'Harbour light', text: 'Dim', fields: {} });
		refused(409, () => deleteRecord(db, kind, ME, ID, first.revision));
		const now = readShared(db, kind, ID);
		const { batch } = remove(kind, ID);
		expect(readAllShared(db, kind)).toEqual(before);
		expect(undoChange(db, ME, batch)).toEqual({ undone: 1, kept: 0 });
		expect(readShared(db, kind, ID)).toEqual(now);
		remove(kind, ID);
	}
});

test('an edit keeps every field, text and link that it does not name', () => {
	const before = readShared(db, 'people', 'person-1')!;
	change('people', 'person-1', { values: { company: 'Example' } });
	expect(readShared(db, 'people', 'person-1')).toEqual({ ...before, revision: expect.any(String), fields: { ...before.fields, company: 'Example' } });
});

test('each type of field takes its values and refuses the others', () => {
	add('places', 'Pier', { coordinates: '50.7, 7.1', rating: '4,5', url: 'https://pier.example/' });
	expect(readShared(db, 'places', ID)!.fields).toEqual({ coordinates: [50.7, 7.1], rating: 4.5, url: 'https://pier.example/' });
	expect(change('places', ID, { values: { coordinates: '50.7, 7.1', rating: '4.5' } }).changed).toBe(0);
	for (const values of [{ coordinates: '91, 7' }, { coordinates: '50.7' }, { coordinates: 'here' }, { rating: 'good' }, { company: 'x' }, { url: 'ftp://x' }])
		refused(422, () => change('places', ID, { values }));
	add('people', 'Ada', { last_contact: '2026-02-28', interests: ['Maps', ' Boats', 'Maps', ''] }, ID);
	expect(readShared(db, 'people', ID)!.fields).toEqual({ last_contact: '2026-02-28', interests: ['Maps', 'Boats'] });
	for (const values of [{ last_contact: '2026-02-30' }, { last_contact: 'May' }, { interests: 'Maps' }]) refused(422, () => change('people', ID, { values }));
	for (const name of ['', ' ', 'a|b', '[[x]]', 'a\nb', 'x'.repeat(201)]) refused(422, () => add('people', name, {}, OTHER));
	refused(422, () => add('people', 'Bo', {}, 'person-2'));
});

test('a new name of a shelf goes to its items, and undo takes both back', () => {
	add('items', 'Old shelf');
	add('items', 'Lamp', { container: 'old shelf' }, OTHER);
	const { batch } = change('items', ID, { name: 'New shelf' });
	expect(readShared(db, 'items', OTHER)!.fields.container).toBe('[[New shelf]]');
	refused(409, () => remove('items', ID));
	expect(undoChange(db, ME, batch)).toEqual({ undone: 2, kept: 0 });
	expect(readShared(db, 'items', OTHER)!.fields.container).toBe('[[old shelf]]');
	expect(readShared(db, 'items', ID)!.name).toBe('Old shelf');
});

/** Writes a record as an import can leave it. */
const imported = (kind: RecordKind, id: string, name: string, fields: Record<string, unknown>, links: unknown[] = []) =>
	db.query(`insert into ${kind} (id, source, name, fields, text, links, extra, hash, imported_at) values (?1, ?1, ?2, ?3, '', ?4, '{}', ?1, '')`)
		.run(id, name, JSON.stringify(fields), JSON.stringify(links));

test('a list never replaces a stored text, and keeps the links that stay', () => {
	imported('people', 'p', 'Ada', { interests: 'Maps and boats' });
	expect(change('people', 'p', { values: { interests: [], company: 'Example' } }).changed).toBe(1);
	expect(refused(409, () => change('people', 'p', { values: { interests: ['Trains'] } }))).toContain('holds a text');
	const link = { in: 'interests', text: '[[Topics/Maps|Old maps]]', id: 'x' };
	imported('people', 'q', 'Bo', { interests: [link.text, '[[Boats]]', 'Trains'] }, [link, { in: 'interests', text: '[[Boats]]', id: 'y' }]);
	change('people', 'q', { values: { interests: ['Maps', 'Trains', 'Kites'] } });
	expect(readShared(db, 'people', 'q')!.fields.interests).toEqual([link.text, 'Trains', 'Kites']);
	expect(JSON.parse(db.query<{ links: string }, []>("select links from people where id = 'q'").get()!.links)).toEqual([link]);
});

test('a new name of a shelf leaves the things on another shelf of that name', () => {
	const on = (id: string | null) => [{ in: 'container', text: '[[Box]]', id }];
	imported('items', 'a', 'Box', {});
	imported('items', 'b', 'Box', {});
	imported('items', 'on-a', 'Lamp', { container: '[[Box]]' }, on('a'));
	imported('items', 'on-b', 'Rope', { container: '[[Box]]' }, on('b'));
	expect(change('items', 'a', { name: 'Red box' }).changed).toBe(1);
	expect(readShared(db, 'items', 'on-a')!.fields.container).toBe('[[Red box]]');
	expect(readShared(db, 'items', 'on-b')!.fields.container).toBe('[[Box]]');
	imported('items', 'c', 'Box', {});
	imported('items', 'on-one', 'Tape', { container: '[[Box]]' }, on(null));
	expect(refused(409, () => change('items', 'b', { name: 'Blue box' }))).toContain('unclear');
	refused(409, () => remove('items', 'c'));
});

test('undo never gives two records one name', () => {
	add('items', 'Old shelf');
	const { batch } = change('items', ID, { name: 'New shelf' });
	add('items', 'old shelf', {}, OTHER);
	expect(refused(409, () => undoChange(db, ME, batch))).toContain('old name');
	remove('items', OTHER);
	expect(undoChange(db, ME, batch)).toEqual({ undone: 1, kept: 0 });
});

test('contact cleanup only removes named contact keys and supports undo', () => {
	const fields = { phones: ['123'], emails: ['a@example.org'], birthday: '2000-01-01', summary: 'Leave alone' };
	db.query("update people set fields = ? where id = 'person-1'").run(JSON.stringify(fields));
	const cleanup = (keys: unknown) => change('people', 'person-1', { values: { remove_contact_fields: keys } });
	for (const keys of [['phones', 'summary'], ['unexpected'], 'phones', []]) refused(422, () => cleanup(keys));
	refused(422, () => change('places', 'place-1', { values: { remove_contact_fields: ['emails'] } }));
	const { batch } = cleanup(['phones', 'birthday']);
	expect(readShared(db, 'people', 'person-1')!.fields).toEqual({ emails: fields.emails, summary: fields.summary });
	undoChange(db, ME, batch);
	expect(readShared(db, 'people', 'person-1')!.fields).toEqual(fields);
});

test('Saved places are available to a trip without changing its days or replacing earlier links', () => {
	const makeTrip = (title: string) => createTrip(db, { title, start: '2030-01-01', end: '2030-01-02', timezone: 'Europe/Berlin', currency: 'EUR' });
	const first = makeTrip('Week');
	const second = makeTrip('Weekend');
	const values = { google_cid: '18446744073709551615', google_url: 'https://maps.google.com/?cid=18446744073709551615' };
	const saved = add('places', 'Pier', { ...values, save_for_trip: first });
	expect(readTrip(db, first)).toMatchObject({ revision: 1, loose: [ID] });
	expect(readShared(db, 'places', ID)!.fields).toEqual(values);
	expect(refused(409, () => remove('places', ID))).toContain('saved for a trip');
	// A deleted trip holds nothing.
	deleteTrip(db, first);
	undoChange(db, ME, remove('places', ID).batch);
	undeleteTrip(db, first);
	expect(add('places', 'Pier', { ...values, save_for_trip: first }).batch).toBe('');
	const pick = { coordinates: '51.51, -0.12', osm_url: 'https://www.openstreetmap.org/way/9' };
	const { batch } = change('places', ID, { values: { ...pick, save_for_trip: second } });
	expect(change('places', ID, { values: { save_for_trip: second } }).changed).toBe(0);
	expect(readTrip(db, second).places[ID]).toMatchObject({ lat: 51.51, lon: -0.12 });
	expect(tripsWithPlace(db, ID).map((trip) => trip.id).sort()).toEqual([first, second].sort());
	expect(readTrip(db, first).loose).toEqual([ID]);
	refused(409, () => changeRecords(db, 'places', ME, [{ id: ID, revision: saved.revision, values: { coordinates: '1, 2' } }]));
	refused(404, () => change('places', ID, { values: { save_for_trip: 'missing' } }));
	refused(422, () => add('items', 'Lamp', { save_for_trip: first }, OTHER));
	// Away again, and only from this trip.
	const away = change('places', ID, { values: { unsave_for_trip: second } });
	expect([readTrip(db, second).loose, readTrip(db, first).loose]).toEqual([[], [ID]]);
	expect(change('places', ID, { values: { unsave_for_trip: second } }).changed).toBe(0);
	undoChange(db, ME, away.batch);
	expect(readTrip(db, second).loose).toEqual([ID]);
	undoChange(db, ME, batch);
	expect(readTrip(db, second).loose).toEqual([]);
	expect(readTrip(db, first).loose).toEqual([ID]);
});

test('what a trip uses stays, also when undo would remove it', () => {
	const place = add('places', 'Pier');
	const item = add('items', 'Lamp', {}, OTHER);
	const trip = createTrip(db, { title: 'Week', start: '2030-01-01', end: '2030-01-02', timezone: 'Europe/Berlin', currency: 'EUR' });
	const { plan } = readTrip(db, trip);
	changeTrip(db, trip, { base_revision: 1, summary: 'x', operations: [{ type: 'add_item', day_id: plan.days[0]!.id, item: blankItem('a', plan, { place_id: ID }) }] });
	changePacking(db, trip, { type: 'add', entries: [{ id: 'l', item_id: OTHER, name: '', count: 1, packed: false }] });
	expect(refused(409, () => remove('places', ID))).toContain('A trip uses it');
	expect(refused(409, () => remove('items', OTHER))).toContain('packing list');
	for (const { batch } of [place, item]) expect(undoChange(db, ME, batch)).toEqual({ undone: 0, kept: 1 });
	expect(tripsWithPlace(db, ID).map((t) => t.title)).toEqual(['Week']);
	refused(409, () => remove('places', 'place-1'));
});

test('the state of a kind changes with its records only', () => {
	const people = stateOf(db, 'people');
	add('places', 'Pier');
	expect(stateOf(db, 'people')).toBe(people);
	const { batch } = add('people', 'Ada');
	expect(stateOf(db, 'people')).not.toBe(people);
	undoChange(db, ME, batch);
	expect(stateOf(db, 'people')).toBe(people);
	db.run("update record_owners set owner = 'vault' where kind = 'people'");
	expect(stateOf(db, 'people')).not.toBe(people);
});

test('a kind moves only when the app holds what the vault holds, and back only with the number of changes', () => {
	db.run("update record_owners set owner = 'vault'");
	let copies = 0;
	const move = (body: object) => moveRecords(db, 'people', parseRecordMove(body), () => `copy-${++copies}`);
	refused(409, () => add('people', 'Ada'));
	refused(422, () => move({ owner: 'app' }));
	refused(422, () => move({ owner: 'me' }));
	const vault = bundle();
	const changed = { ...vault, people: [{ ...vault.people[0]!, text: 'New' }] };
	refused(409, () => move({ owner: 'app', bundle: changed, write: true }));
	refused(409, () => move({ owner: 'app', bundle: { ...vault, people: [] }, write: true }));
	expect(move({ owner: 'app', bundle: vault })).toMatchObject({ written: false, problem: null });
	expect([recordReport(db, 'people').owner, copies]).toEqual(['vault', 0]);
	expect(move({ owner: 'app', bundle: vault, write: true })).toMatchObject({ owner: 'app', written: true, backup: 'copy-1' });
	expect(recordReport(db, 'places').owner).toBe('vault');
	expect(importBundle(db, parseBundle(changed), () => {}).people).toMatchObject({ refused: 1, changed: 0 });
	add('people', 'Ada');
	refused(409, () => move({ owner: 'vault', write: true }));
	expect(move({ owner: 'vault', accept_edited: 1, write: true }).owner).toBe('vault');
});

test('the list searches names, fields and notes, and the form shows a list line by line', () => {
	add('people', 'Zoë', { relation: 'Friend', last_contact: '2026-05-01', interests: ['Maps', 'Boats'] }, ID, 'Met in the harbour');
	add('people', 'Ben', { relation: 'Work', last_contact: '2026-06-01' }, OTHER);
	const names = (search: string, filter = '', order: Order = 'name') => recordList(recordRows(db, 'people'), search, filter, order).rows.map((r) => r.name);
	expect(names('zoe')).toEqual(['Zoë']);
	expect(names('harbour maps')).toEqual(['Zoë']);
	expect(names('', 'Work')).toEqual(['Ben']);
	expect(names('', '', 'recent')).toEqual(['Ben', 'Zoë', 'Name of person-1']);
	// Someone without a date is not the one that I met longest ago.
	expect(names('', '', 'oldest')).toEqual(['Zoë', 'Ben', 'Name of person-1']);
	expect(names('', PICKED)).toContain('Ben');
	changeRecords(db, 'people', ME, [{ id: OTHER, revision: readShared(db, 'people', OTHER)!.revision, values: { summary: 'Bakes bread' } }]);
	expect(names('', PICKED)).not.toContain('Ben');
	expect(formOf('people', readShared(db, 'people', ID)!.fields, ['interests'])).toMatchObject([{ name: 'interests', value: 'Maps\nBoats' }]);
});

test('the events start with the next one, and one that still runs is not over', () => {
	for (const [n, name, day, end_day] of [[1, 'Past', '2027-01-01', ''], [2, 'Long past', '2026-05-01', ''], [3, 'Later', '2027-03-01', ''], [4, 'Runs', '2027-01-08', '2027-01-12'], [5, 'Without a day', '', ''], [6, 'Today', '2027-01-10', '']] as const)
		add('events', name, { day, end_day }, `${String(n).repeat(8)}-1111-4111-8111-111111111111`);
	expect(recordList(recordRows(db, 'events'), '', '', 'next', '2027-01-10').rows.map((r) => r.name)).toEqual(['Runs', 'Today', 'Later', 'Past', 'Long past', 'Without a day']);
});

test('events and outfits check their times, days and pieces', () => {
	createRecord(db, 'events', ME, { id: ID, name: 'Concert', values: { verdict: 'go', day: '2027-02-28', time: '20:00', url: 'https://events.example/a' }, text: '' });
	const revision = () => readShared(db, 'events', ID)!.revision;
	const set = (values: Record<string, unknown>) => changeRecords(db, 'events', ME, [{ id: ID, revision: revision(), values }]);
	refused(422, () => set({ time: '24:00' }));
	refused(422, () => set({ day: '2027-02-29' }));
	refused(422, () => set({ verdict: 'perhaps' }));
	set({ verdict: '', time: '' });
	expect(readShared(db, 'events', ID)!.fields).toEqual({ day: '2027-02-28', url: 'https://events.example/a' });

	const piece = readAllShared(db, 'items')[0]!.id;
	createRecord(db, 'outfits', ME, { id: OTHER, name: 'Rain', values: { pieces: [piece], worn: ['2027-01-02', '2027-01-05', '2027-01-02'] }, text: '' });
	expect(readShared(db, 'outfits', OTHER)!.fields).toEqual({ pieces: [piece], worn: ['2027-01-05', '2027-01-02'] });
	refused(422, () => createRecord(db, 'outfits', ME, { id: crypto.randomUUID(), name: 'Gone', values: { pieces: ['nothing'] }, text: '' }));
	refused(422, () => createRecord(db, 'outfits', ME, { id: crypto.randomUUID(), name: 'Bad', values: { worn: ['soon'] }, text: '' }));
});

test('a project has a state, a next step and a goal, and a change goes back', () => {
	createRecord(db, 'goals', ME, { id: OTHER, name: 'Sail once', values: {}, text: '' });
	add('projects', 'Boat', { priority: '1', next: 'Ask the harbour', due: '2027-05-01', goal: OTHER });
	const first = readShared(db, 'projects', ID)!.fields;
	expect(first).toEqual({ priority: '1', next: 'Ask the harbour', due: '2027-05-01', goal: OTHER });
	refused(422, () => change('projects', ID, { values: { status: 'active' } }));
	refused(422, () => change('projects', ID, { values: { priority: '4' } }));
	refused(422, () => change('projects', ID, { values: { goal: 'nothing' } }));
	const { batch } = change('projects', ID, { values: { status: 'waiting', next: '' } });
	expect(readShared(db, 'projects', ID)!.fields).toEqual({ priority: '1', due: '2027-05-01', goal: OTHER, status: 'waiting' });
	undoChange(db, ME, batch);
	expect(readShared(db, 'projects', ID)!.fields).toEqual(first);
});

test('an idea becomes a task with the same ID, and a reminder needs a date with a time', () => {
	createRecord(db, 'tasks', ME, { id: ID, name: 'A folding shelf', values: { status: 'idea', minutes: '45' }, text: '' });
	const set = (values: Record<string, unknown>) => changeRecords(db, 'tasks', ME, [{ id: ID, revision: readShared(db, 'tasks', ID)!.revision, values }]);
	refused(422, () => set({ remind_at: '2027-01-05' }));
	refused(422, () => set({ remind_at: '2027-01-05T09:00T10:00' }));
	set({ status: 'open', remind_at: '2027-01-05T09:00' });
	expect(readShared(db, 'tasks', ID)!.fields).toEqual({ status: 'open', minutes: 45, remind_at: '2027-01-05T09:00' });
});

test('a reminder moves with the day of its task, unless the change names it', () => {
	const set = (values: Record<string, unknown>) => change('tasks', ID, { values });
	const reminder = () => readShared(db, 'tasks', ID)!.fields.remind_at;
	setSystemTime(new Date('2027-01-02T12:00:00Z'));
	add('tasks', 'Water the plants', { due: '2026-12-28', repeat: 'weekly', remind_at: '2026-12-27T18:00' });
	set({ due: '2027-01-03' });
	expect(reminder()).toBe('2027-01-02T18:00');
	const { next } = set({ status: 'done' });
	expect(readShared(db, 'tasks', next![0]!.id)!.fields).toMatchObject({ due: '2027-01-10', remind_at: '2027-01-09T18:00' });
	set({ status: 'open' });
	// Not the day, or not a new one.
	set({ summary: 'Balcony first', due: '2027-01-03' });
	expect(reminder()).toBe('2027-01-02T18:00');
	// The apps send both.
	set({ due: '2027-02-01', remind_at: '2027-02-01T09:00' });
	expect(reminder()).toBe('2027-02-01T09:00');
	// Without a day there is no distance to keep.
	set({ due: '' });
	set({ due: '2027-03-01' });
	expect(reminder()).toBe('2027-02-01T09:00');
});

test('a closed task knows its day, and an open one has none', () => {
	createRecord(db, 'tasks', ME, { id: ID, name: 'Water the plants', values: {}, text: '' });
	const set = (values: Record<string, unknown>) => changeRecords(db, 'tasks', ME, [{ id: ID, revision: readShared(db, 'tasks', ID)!.revision, values }]);
	const { batch } = set({ status: 'done' });
	expect(readShared(db, 'tasks', ID)!.fields.closed_on).toMatch(/^\d{4}-\d\d-\d\d$/);
	undoChange(db, ME, batch);
	expect(readShared(db, 'tasks', ID)!.fields).toEqual({});
	set({ status: 'done' });
	set({ status: 'doing' });
	expect(readShared(db, 'tasks', ID)!.fields).toEqual({ status: 'doing' });
});

const openTasks = (name: string) => readAllShared(db, 'tasks').filter((t) => t.name === name && !['done', 'cancelled'].includes(String(t.fields.status)));
const allTasks = (name: string) => readAllShared(db, 'tasks').filter((t) => t.name === name);

test('a finished repeating task adds the next one in the same change, and one undo takes both back', () => {
	setSystemTime(new Date('2027-01-06T12:00:00Z'));
	const values = { due: '2027-01-04', repeat: 'weekly', remind_at: '2027-01-03T18:00', priority: 'now', project: 'Home', minutes: '15' };
	add('tasks', 'Water the plants', values, ID, '- [x] Balcony\n- [ ] Kitchen');
	const before = allTasks('Water the plants');
	const { batch, changed, next } = change('tasks', ID, { values: { status: 'done' } });
	expect(changed).toBe(1);
	const [open] = openTasks('Water the plants');
	expect(next).toEqual([{ id: open!.id, name: 'Water the plants', due: '2027-01-11' }]);
	expect(open).toMatchObject({
		fields: { due: '2027-01-11', repeat: 'weekly', remind_at: '2027-01-10T18:00', project: 'Home', minutes: 15 },
		text: '- [ ] Balcony\n- [ ] Kitchen'
	});
	// With the priority it would be under Now at once.
	expect(open!.fields).not.toHaveProperty('priority');
	expect(open!.fields).not.toHaveProperty('status');
	expect(readShared(db, 'tasks', ID)!.fields).toMatchObject({ status: 'done', closed_on: '2027-01-06' });
	expect(undoChange(db, ME, batch)).toEqual({ undone: 2, kept: 0 });
	expect(allTasks('Water the plants')).toEqual(before);
	// The next one has its own life: it is finished in its turn.
	change('tasks', ID, { values: { status: 'done' } });
	setSystemTime(new Date('2027-01-11T12:00:00Z'));
	change('tasks', openTasks('Water the plants')[0]!.id, { values: { status: 'done' } });
	expect(openTasks('Water the plants').map((t) => t.fields.due)).toEqual(['2027-01-18']);
	expect(allTasks('Water the plants')).toHaveLength(3);
});

test('a task opened again takes back a next one that nobody changed, and never starts a second series', () => {
	setSystemTime(new Date('2027-01-06T12:00:00Z'));
	add('tasks', 'Back up', { due: '2027-01-06', repeat: 'daily' });
	change('tasks', ID, { values: { status: 'done' } });
	change('tasks', ID, { values: { status: 'open' } });
	expect(allTasks('Back up').map((t) => t.id)).toEqual([ID]);
	const { next } = change('tasks', ID, { values: { status: 'done' } });
	change('tasks', next![0]!.id, { values: { summary: 'With the blue cable' } });
	change('tasks', ID, { values: { status: 'open' } });
	expect(openTasks('Back up')).toHaveLength(2);
	expect(change('tasks', ID, { values: { status: 'done' } })).not.toHaveProperty('next');
	expect(openTasks('Back up').map((t) => t.fields.summary)).toEqual(['With the blue cable']);
});

test('only a finished repeating task has a next one', () => {
	setSystemTime(new Date('2027-01-06T12:00:00Z'));
	refused(422, () => add('tasks', 'Bad', { repeat: 'hourly' }));
	add('tasks', 'Pay the club', { due: '2027-01-06', repeat: 'yearly' });
	add('tasks', 'Once', { due: '2027-01-06' }, OTHER);
	expect(change('tasks', OTHER, { values: { status: 'done' } })).not.toHaveProperty('next');
	// Cancelled ends the series, also when its state changes to done later.
	change('tasks', ID, { values: { status: 'cancelled' } });
	change('tasks', ID, { values: { status: 'done' } });
	expect(allTasks('Pay the club')).toHaveLength(1);
	// Doing is a state on the way, and a value that only came back changes nothing.
	change('tasks', ID, { values: { status: 'doing' } });
	expect(change('tasks', ID, { values: { status: 'doing' } })).toEqual({ batch: '', changed: 0 });
	change('tasks', ID, { values: { status: 'done', repeat: '' } });
	expect(openTasks('Pay the club')).toEqual([]);
});

test('without a due day the reminder or today counts, and the 31st comes back after February', () => {
	setSystemTime(new Date('2027-01-06T12:00:00Z'));
	add('tasks', 'Stretch', { repeat: 'weekly' });
	expect(change('tasks', ID, { values: { status: 'done' } }).next![0]!.due).toBe('2027-01-13');
	add('tasks', 'Call home', { repeat: 'weekly', remind_at: '2027-01-05T18:00' }, OTHER);
	const { next } = change('tasks', OTHER, { values: { status: 'done' } });
	expect(readShared(db, 'tasks', next![0]!.id)!.fields).toEqual({ repeat: 'weekly', due: '2027-01-12', remind_at: '2027-01-12T18:00' });

	const rent = '33333333-3333-4333-8333-333333333333';
	add('tasks', 'Check the meter', { due: '2027-01-31', repeat: 'monthly' }, rent);
	const february = change('tasks', rent, { values: { status: 'done' } }).next![0]!;
	expect(february.due).toBe('2027-02-28');
	expect(change('tasks', february.id, { values: { status: 'done' } }).next![0]!.due).toBe('2027-03-31');
	// A day that the owner chose starts again from there.
	change('tasks', february.id, { values: { status: 'open', due: '2027-02-27' } });
	change('tasks', february.id, { values: { due: '2027-02-28' } });
	expect(change('tasks', february.id, { values: { status: 'done' } }).next![0]!.due).toBe('2027-03-28');
});

test('several tasks finish together, also a task and its next one', () => {
	setSystemTime(new Date('2027-01-06T12:00:00Z'));
	add('tasks', 'Sweep', { due: '2027-01-06', repeat: 'daily' });
	add('tasks', 'Dust', { due: '2027-01-06', repeat: 'daily' }, OTHER);
	const edits = (values: Record<string, unknown>, ids: string[]) => ids.map((id) => ({ id, revision: readShared(db, 'tasks', id)!.revision, values }));
	const { batch, next } = changeRecords(db, 'tasks', ME, edits({ status: 'done' }, [ID, OTHER]));
	expect(next!.map((t) => t.name)).toEqual(['Sweep', 'Dust']);
	// The next one is named in the same change, so it stays.
	changeRecords(db, 'tasks', ME, edits({ status: 'open', summary: 'Both' }, [ID, next![0]!.id]));
	expect(openTasks('Sweep')).toHaveLength(2);
	expect(undoChange(db, ME, batch)).toEqual({ undone: 2, kept: 2 });
});

test('hours are set as one change, and a day has one record', () => {
	const parts = { work: ['09:00-17:00'], free: ['18:00-21:00'] };
	const revisionOn = (weekday: string) => readAllShared(db, 'hours').find((h) => h.fields.weekday === weekday)?.revision ?? null;
	const { batch, changed } = saveHours(db, ME, ['mon', 'tue'].map((weekday) => ({ weekday, revision: null, parts })));
	expect(changed).toBe(2);
	expect(readAllShared(db, 'hours').map((h) => h.fields)).toEqual([{ weekday: 'mon', ...parts }, { weekday: 'tue', ...parts }]);
	// Another device saw no record yet, or an older one.
	refused(409, () => saveHours(db, ME, [{ weekday: 'mon', revision: null, parts }]));
	refused(422, () => saveHours(db, ME, [{ weekday: 'wed', revision: null, parts: { work: ['25:00-26:00'], free: [] } }]));
	refused(422, () => saveHours(db, ME, [{ revision: null, parts }]));
	refused(409, () => createRecord(db, 'hours', ME, { id: crypto.randomUUID(), name: 'mon', values: { weekday: 'mon' }, text: '' }));
	expect(saveHours(db, ME, [{ weekday: 'mon', revision: revisionOn('mon'), parts }])).toEqual({ batch: '', changed: 0 });
	saveHours(db, ME, [{ weekday: 'mon', revision: revisionOn('mon'), parts: null }]);
	expect(revisionOn('mon')).toBeNull();
	// The newer deletion of Monday stays, and Tuesday goes back.
	expect(undoChange(db, ME, batch)).toEqual({ undone: 1, kept: 1 });
	expect(readAllShared(db, 'hours')).toEqual([]);
});

test('undo never gives a day a second record', () => {
	const old = { work: ['09:00-17:00'], free: ['18:00-21:00'] }, newer = { work: ['10:00-12:00'], free: ['13:00-15:00'] };
	saveHours(db, ME, ['mon', 'tue'].map((weekday) => ({ weekday, revision: null, parts: old })));
	const days = readAllShared(db, 'hours');
	const reset = saveHours(db, ME, days.map(({ revision, fields }) => ({ weekday: String(fields.weekday), revision, parts: null })));
	saveHours(db, ME, [{ weekday: 'mon', revision: null, parts: newer }]);
	expect(undoChange(db, ME, reset.batch)).toEqual({ undone: 1, kept: 1 });
	expect(readAllShared(db, 'hours').map((h) => h.fields).toSorted((a, b) => String(a.weekday).localeCompare(String(b.weekday)))).toEqual([{ weekday: 'mon', ...newer }, { weekday: 'tue', ...old }]);
	// The other days can still be saved.
	expect(saveHours(db, ME, [{ weekday: 'wed', revision: null, parts: old }]).changed).toBe(1);
});

test('a device loads only what changed, and everything when its copy does not fit the history', () => {
	add('items', 'Lighthouse', { brand: 'Lumo' });
	add('items', 'Harbour', {}, OTHER);
	const since = changeCursor(db), state = stateOf(db, 'items');
	expect(changesSince(db, 'items', since, state)).toEqual({ cursor: since, changed: [], deleted: [] });

	const NEW = '33333333-3333-4333-8333-333333333333';
	change('items', ID, { values: { brand: 'Other' } });
	change('items', ID, { name: 'Lighthouse lamp' });
	remove('items', OTHER);
	add('items', 'Pier', {}, NEW);
	add('places', 'Pier');
	const delta = changesSince(db, 'items', since, state)!;
	expect(delta).toEqual({ cursor: changeCursor(db), changed: [readShared(db, 'items', ID)!, readShared(db, 'items', NEW)!], deleted: [OTHER] });
	// An item that came and went in between is only gone.
	remove('items', NEW);
	expect(changesSince(db, 'items', since, state)!.deleted).toEqual([OTHER, NEW]);

	// A copy of another state, a cursor from a newer database, and a kind of the vault.
	expect(changesSince(db, 'items', since, '"other"')).toBeNull();
	expect(changesSince(db, 'items', since, null)).toBeNull();
	expect(changesSince(db, 'items', changeCursor(db) + 1, stateOf(db, 'items'))).toBeNull();
	// The vault or a restored backup changed a record without the history. The next change must not hide that.
	const other = readAllShared(db, 'items').find(({ id }) => id !== ID)!;
	db.query("update items set hash = 'elsewhere' where id = ?").run(other.id);
	change('items', ID, { name: 'Lighthouse' });
	expect(changesSince(db, 'items', since, state)).toBeNull();
	db.run("update record_owners set owner = 'vault' where kind = 'items'");
	expect(changesSince(db, 'items', since, state)).toBeNull();
});
