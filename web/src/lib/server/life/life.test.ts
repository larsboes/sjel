import type { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { RequestError } from '../body.js';
import { planning } from '../finance/planning.js';
import { finance } from '../overview/finance.js';
import type { Freshness } from '../overview/views.js';
import { sample } from '../../../../test/finance-sample.js';
import { migrate, openDatabase } from '../database.js';
import { changeRecords, createRecord, deleteRecord, undoChange } from '../records/edit.js';
import type { RecordKind } from '../records/fields.js';
import { records } from '../records/migrations.js';
import { moveRecords } from '../records/owner.js';
import { readAllShared, readShared } from '../records/store.js';
import { taskForm } from '../tasks.js';
import { rooms } from '../rooms/migrations.js';
import { trips } from '../trips/migrations.js';
import { createTrip, deleteTrip, undeleteTrip } from '../trips/service.js';
import { settings } from '../settings/migrations.js';
import { markWeek, week } from './week.js';
import { exportLife, toCanvas } from './export.js';
import { areasOf, goalMarks, goalPage, goalsOf, lifeCopy, pinsOf, unanswered, yearsAt } from './views.js';
import { decodeLife, picturesOf } from '#lib/life/offline.js';
import { readPicture, storePicture, storeSmall, withoutNotes } from './pictures.js';

const ME = 'me@example.com';
const idOf = (n: number) => `${String(n).repeat(8)}-1111-4111-8111-111111111111`;
let db: Database;
let folder: string;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms]);
	folder = mkdtempSync(join(tmpdir(), 'sjel-life-'));
});
afterEach(() => rmSync(folder, { recursive: true, force: true }));

const add = (kind: RecordKind, n: number, name: string, values: Record<string, unknown> = {}) => createRecord(db, kind, ME, { id: idOf(n), name, values, text: '' });
const fields = (kind: RecordKind, n: number) => readShared(db, kind, idOf(n))!.fields;
const edit = (kind: RecordKind, n: number, values: Record<string, unknown>) => ({ id: idOf(n), revision: readShared(db, kind, idOf(n))!.revision, values });
const change = (kind: RecordKind, n: number, values: Record<string, unknown>) => changeRecords(db, kind, ME, [edit(kind, n, values)]);

test('review checkpoints cover only seen changes, survive a reload and undo independently per login', () => {
	migrate(db, [settings]);
	add('goals', 1, 'Garden', { by: '2030' });
	const trip = createTrip(db, { title: 'Coast', start: null, end: null, timezone: 'Europe/Lisbon', currency: 'EUR' });
	deleteTrip(db, trip);
	const hidden = week(db, ME);
	expect(hidden.entries).toHaveLength(1);
	undeleteTrip(db, trip);
	const save = (revision: string, undo = false) => markWeek(db, ME, { revision, undo });
	expect(() => save(hidden.revision)).toThrow('Refresh');
	const initial = week(db, ME);
	expect(initial.entries.map((e) => e.kind).sort()).toEqual(['Goal', 'Trip']);
	save(initial.revision);
	expect(week(db, ME).entries).toEqual([]);
	expect(week(db, 'second@example.com').entries).toHaveLength(2);
	change('goals', 1, { by: '2032' });
	const newer = week(db, ME);
	expect(newer.entries[0]!.detail).toContain('2030 → 2032');
	add('tasks', 2, 'Book');
	expect(() => save(newer.revision)).toThrow('Refresh');
	const done = save(week(db, ME).revision);
	expect(save(done.revision, true).entries.map((e) => e.kind).sort()).toEqual(['Goal', 'Task']);
});

function refused(status: number, work: () => unknown) {
	const dump = () => (['goals', 'pins', 'tasks'] as const).map((kind) => readAllShared(db, kind));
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
}

test('a goal needs only a name, and takes a year, pins and links', () => {
	add('pins', 1, 'Pier', { area: 'Home', x: '-120', y: '40', width: '320', height: '240' });
	expect(fields('pins', 1)).toEqual({ area: 'home', x: -120, y: 40, width: 320, height: 240 });
	add('goals', 1, 'Live by the water');
	expect(fields('goals', 1)).toEqual({});
	change('goals', 1, { by: '2028', cover: idOf(1), pins: [idOf(1), idOf(1)], links: ['/trips/7', 'https://pier.example/a'] });
	expect(fields('goals', 1)).toEqual({ by: 2028, cover: idOf(1), pins: [idOf(1)], links: ['/trips/7', 'https://pier.example/a'] });
	for (const values of [{ by: 'this year' }, { by: '28' }, { cover: idOf(9) }, { pins: [idOf(1), idOf(9)] }, { pins: idOf(1) }, { links: ['//evil.example'] }, { links: ['/\\evil.example'] }, { links: ['javascript:alert(1)'] }])
		refused(422, () => change('goals', 1, values));
	for (const values of [{ x: '1.5' }, { x: '--1' }, { width: '-3' }, { picture: '../../sjel.sqlite' }, { url: 'ftp://x' }]) refused(422, () => change('pins', 1, values));
	refused(409, () => moveRecords(db, 'goals', { owner: 'vault' } as never, () => ''));
});

const fresh: Freshness = { name: 'finance', label: 'Finance', state: 'ok', time: '', at: null, age: '' };
test('year planning saves a batch, keeps links and unknown pin IDs, and undoes both targets', () => {
	add('pins', 1, 'Pier');
	add('goals', 1, 'Boat', { pins: [idOf(1)] });
	add('goals', 2, 'Course');
	deleteRecord(db, 'pins', ME, idOf(1), readShared(db, 'pins', idOf(1))!.revision);
	const { batch } = changeRecords(db, 'goals', ME, [
		edit('goals', 1, { by: '2032', target_eur: '400,50' }), edit('goals', 2, { target_eur: '100' })
	]);
	const plan = planning(db, null, fresh);
	expect(plan.targets.map((t) => [t.amount, t.due])).toEqual([[400.5, '2032-12-31'], [100, null]]);
	expect(fields('goals', 1).pins).toEqual([idOf(1)]);
	expect(plan.problem).toBeTruthy();
	undoChange(db, ME, batch);
	expect(planning(db, null, fresh).targets).toEqual([]);
	refused(422, () => change('goals', 1, { target_eur: '-5' }));
});

test('securities need a dated broker total, while unrelated gaps only disable crash comparisons', () => {
	const snapshot = finance(sample, '');
	const broker = snapshot.net_worth!.securities!;
	const plan = () => planning(db, snapshot, fresh, Date.parse('2026-12-29T12:00Z'));
	expect(plan().problem).toBeTruthy();
	broker.missing = [];
	expect(plan().crashes[0]).toEqual({ fall: '20', after: 26800 });
	snapshot.risk!.complete = false;
	expect(plan()).toMatchObject({ problem: '', value: 35000, crashes: [] });
	expect(planning(db, snapshot, { ...fresh, state: 'old' }).problem).toBeTruthy();
	broker.as_of = null;
	expect(plan().problem).toBeTruthy();
});

test('a deleted pin leaves the goal alone, and undo brings the link back', () => {
	add('pins', 1, 'Pier');
	add('pins', 2, 'Boat');
	add('goals', 1, 'Live by the water', { cover: idOf(1), pins: [idOf(1)] });
	const { batch } = deleteRecord(db, 'pins', ME, idOf(1), readShared(db, 'pins', idOf(1))!.revision);
	// The lost pin stays in the list, so adding another one still works.
	change('goals', 1, { pins: [idOf(1), idOf(2)] });
	undoChange(db, ME, batch);
	expect(readShared(db, 'pins', idOf(1))!.name).toBe('Pier');
	expect(fields('goals', 1)).toEqual({ cover: idOf(1), pins: [idOf(1), idOf(2)] });
});

test('three goals are in focus at most, also after undo, and one change can swap two', () => {
	for (const n of [1, 2, 3]) add('goals', n, `Goal ${n}`, { focus: 'yes' });
	refused(409, () => add('goals', 4, 'Goal 4', { focus: 'yes' }));
	add('goals', 4, 'Goal 4');
	refused(409, () => change('goals', 4, { focus: 'yes' }));
	const { batch } = changeRecords(db, 'goals', ME, [edit('goals', 4, { focus: 'yes' }), edit('goals', 1, { focus: 'no' })]);
	expect(undoChange(db, ME, batch)).toEqual({ undone: 2, kept: 0 });
	const done = change('goals', 1, { status: 'done' });
	change('goals', 4, { focus: 'yes' });
	refused(409, () => undoChange(db, ME, done.batch));
});

test('a move of several pins is one change, and an old revision moves none', () => {
	add('pins', 1, 'Pier', { x: '0', y: '0' });
	add('pins', 2, 'Boat', { x: '10', y: '0' });
	const old = edit('pins', 2, { x: '99' });
	const { batch, changed } = changeRecords(db, 'pins', ME, [edit('pins', 1, { x: '50' }), edit('pins', 2, { x: '60' })]);
	expect(changed).toBe(2);
	refused(409, () => changeRecords(db, 'pins', ME, [edit('pins', 1, { x: '70' }), old]));
	undoChange(db, ME, batch);
	expect([fields('pins', 1).x, fields('pins', 2).x]).toEqual([0, 10]);
});

test('a goal lends its picture to its steps and to the pages it links to, and the one in focus wins', () => {
	const [one, two] = ['a'.repeat(64), 'b'.repeat(64)];
	add('pins', 1, 'One', { picture: one });
	add('pins', 2, 'Two', { picture: two });
	const links = ['/projects/plan/Projects/Home/Home'];
	add('goals', 3, 'Quiet', { pins: [idOf(1)], links });
	add('goals', 4, 'In focus', { pins: [idOf(2)], focus: 'yes', links });
	add('goals', 5, 'Done', { pins: [idOf(1)], status: 'done', links: ['/trips/x'] });
	add('tasks', 6, 'Step', { goal: idOf(3) });
	expect(goalMarks(db)).toEqual({ steps: { [idOf(6)]: { name: 'Quiet', picture: one } }, pictures: { [links[0]!]: two } });
});

test('a device keeps the open goals with their open steps, and no amount', () => {
	const picture = 'c'.repeat(64);
	add('pins', 1, 'Pier', { picture });
	add('goals', 2, 'Live by the water', { area: 'home', by: '2030', pins: [idOf(1)], why: 'Quiet mornings.', done_when: 'The keys.', focus: 'yes', target_eur: '1234.00' });
	add('goals', 3, 'Someday');
	add('goals', 4, 'Over', { status: 'dropped' });
	add('tasks', 5, 'Call the harbour', { goal: idOf(2) });
	add('tasks', 6, 'Look at maps', { goal: idOf(2), status: 'done' });
	const copy = JSON.parse(JSON.stringify(lifeCopy(db, 1000)));
	expect(copy).toEqual({ schema: 1, saved_at: 1000, goals: [
		{ id: idOf(2), name: 'Live by the water', picture, area: 'home', why: 'Quiet mornings.', done_when: 'The keys.', focus: true, by: 2030, steps: ['Call the harbour'] },
		{ id: idOf(3), name: 'Someday', picture: '', area: '', why: '', done_when: '', focus: false, by: null, steps: [] }
	] });
	expect(decodeLife(copy)).toEqual(copy);
	expect(picturesOf(copy)).toEqual([`/api/life/pictures/${picture}?size=small`]);
	for (const bad of [null, {}, { ...copy, schema: 2 }, { ...copy, saved_at: -1 }, { ...copy, goals: null }, { ...copy, goals: [{ ...copy.goals[0], steps: null }] }, { ...copy, goals: [null] }]) expect(decodeLife(bad)).toBeNull();
});

test('a step of a goal is a task, and the form of a task keeps the goal', () => {
	add('goals', 1, 'Live by the water');
	add('tasks', 1, 'Call the harbour', { goal: idOf(1) });
	refused(422, () => add('tasks', 2, 'Other', { goal: idOf(9) }));
	expect(taskForm(db, []).map((field) => field.name)).not.toContain('goal');
	change('tasks', 1, { priority: 'now' });
	expect(fields('tasks', 1)).toEqual({ goal: idOf(1), priority: 'now' });
	add('projects', 3, 'Boat', { goal: idOf(1), next: 'Paint it' });
	expect(exportLife(db).steps.map((step) => step.name)).toEqual(['Call the harbour']);
	expect(exportLife(db).projects.map(({ name, fields }) => [name, fields.next])).toEqual([['Boat', 'Paint it']]);
});

test('the pages show the next step, a picture and what needs an answer', () => {
	const picture = 'd'.repeat(64);
	add('pins', 1, 'Pier', { area: 'home', picture, x: '0', y: '0', width: '240', height: '200' });
	add('pins', 2, 'Quote', { area: 'work', line: 'Slow down' });
	add('goals', 1, 'Live by the water', { area: 'home', by: '2026', pins: [idOf(2), idOf(1)] });
	add('goals', 2, 'Someday');
	add('tasks', 1, 'Call', { goal: idOf(1), status: 'done' });
	add('tasks', 2, 'Look', { goal: idOf(1) });
	add('tasks', 3, 'Pack', { goal: idOf(1), status: 'doing' });
	add('tasks', 4, 'No', { goal: idOf(1), status: 'cancelled' });
	const goals = goalsOf(db);
	expect(goals.map(({ name, picture }) => [name, picture])).toEqual([['Live by the water', picture], ['Someday', '']]);
	expect(goals[0]!.steps.map(({ name }) => name)).toEqual(['Pack', 'Look', 'Call']);
	// An idea is no step. The open ones follow the task page, so the one for now comes before the first by name.
	add('tasks', 5, 'A maybe', { goal: idOf(1), status: 'idea' });
	add('tasks', 6, 'Zip the bag', { goal: idOf(1), priority: 'now' });
	expect(goalsOf(db)[0]).toMatchObject({ steps: [{ name: 'Pack' }, { name: 'Zip the bag' }, { name: 'Look' }, { name: 'Call' }], ideas: [{ name: 'A maybe' }] });
	expect(pinsOf(db).map(({ box }) => box?.width)).toEqual([240, undefined]);
	// The share sheet of the iPhone sends a shape without a place.
	add('pins', 3, 'Shared', { width: '240', height: '144' });
	expect(pinsOf(db).find(({ name }) => name === 'Shared')).toMatchObject({ size: { width: 240, height: 144 }, box: null });
	expect(areasOf(goals, pinsOf(db))).toEqual([{ name: 'home', goals: 1, picture }, { name: 'work', goals: 0, picture: '' }]);
	// In November the year still runs. In December and later it asks.
	const at = (date: string) => yearsAt(Date.parse(`${date}T12:00:00Z`));
	expect(at('2026-11-30')).toEqual({ ending: 2025, next: 2026 });
	expect(at('2026-12-01')).toEqual({ ending: 2026, next: 2027 });
	expect(at('2027-01-05')).toEqual({ ending: 2026, next: 2027 });
	expect(unanswered(goals, at('2026-11-30'))).toEqual([]);
	expect(unanswered(goals, at('2026-12-01'))).toHaveLength(1);
	change('goals', 1, { links: ['/trips/none', 'https://pier.example/a'] });
	const page = goalPage(db, [], idOf(1))!;
	expect(page.links.map(({ label }) => label)).toEqual(['/trips/none', 'pier.example']);
	expect(goalPage(db, [], idOf(9))).toBeNull();
});

// --- Pictures --------------------------------------------------------------------------------------

const segment = (marker: number, content: Buffer | string) => {
	const body = Buffer.from(content as string, 'latin1');
	return Buffer.concat([Buffer.from([0xff, marker, (body.length + 2) >> 8, (body.length + 2) & 255]), body]);
};
function jpeg(width: number, height: number, ...notes: Buffer[]) {
	const frame = Buffer.from([8, height >> 8, height & 255, width >> 8, width & 255, 1, 1, 0x11, 0]);
	return Buffer.concat([Buffer.from([0xff, 0xd8]), segment(0xe0, 'JFIF\0'), ...notes, segment(0xc0, frame), segment(0xda, 'scan'), Buffer.from('pixels'), Buffer.from([0xff, 0xd9])]);
}
const files = () => readdirSync(join(folder, 'media/life')).sort();

test('a picture loses its position and its notes, and keeps its colours', () => {
	const plain = jpeg(800, 600);
	const colours = segment(0xe2, 'ICC_PROFILE\0\x01\x01profile');
	const full = Buffer.concat([
		jpeg(800, 600, segment(0xe1, 'Exif\0\0GPS 50.7'), segment(0xe1, 'http://ns.adobe.com/xap/'), segment(0xed, 'Pier Town'), segment(0xe2, 'MPF\0'), segment(0xfe, 'a comment'), colours),
		jpeg(4000, 3000, segment(0xe1, 'Exif\0\0GPS 50.7'))
	]);
	expect(Buffer.from(withoutNotes(full).bytes).equals(jpeg(800, 600, colours))).toBe(true);
	expect(Buffer.from(withoutNotes(plain).bytes).equals(plain)).toBe(true);
	expect(withoutNotes(plain).side).toBe(800);
});

test('a wrong or a large file is refused and stores nothing', () => {
	const whole = jpeg(800, 600);
	const wrong = [Buffer.alloc(0), Buffer.from('<svg onload="x">'), Buffer.from('89504e470d0a1a0a', 'hex'), whole.subarray(0, -2), whole.subarray(0, 12), Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 0]), jpeg(1601, 10)];
	for (const bytes of wrong) expect(() => storePicture(folder, bytes)).toThrow(RequestError);
	expect(() => storeSmall(folder, 'a'.repeat(64), jpeg(10, 10))).toThrow(RequestError);
	expect(readdirSync(folder)).toEqual([]);
});

test('the same picture is stored once, and nothing replaces it', async () => {
	const { id } = storePicture(folder, jpeg(1600, 900));
	expect(storePicture(folder, jpeg(1600, 900, segment(0xfe, 'later')))).toEqual({ id });
	expect(files()).toEqual([`${id}.jpg`]);
	expect((await readPicture(folder, id, 'small'))!.length).toBe(jpeg(1600, 900).length);
	expect(() => storeSmall(folder, id, jpeg(1600, 900))).toThrow(RequestError);
	storeSmall(folder, id, jpeg(480, 270));
	storeSmall(folder, id, jpeg(100, 100));
	expect(withoutNotes((await readPicture(folder, id, 'small'))!).side).toBe(480);
	expect(files()).toEqual([`${id}-small.jpg`, `${id}.jpg`]);
	for (const other of ['../../sjel.sqlite', 'b'.repeat(64)]) expect(await readPicture(folder, other, 'large')).toBeNull();
});

test('the board becomes a canvas with groups below the pins', () => {
	const picture = 'c'.repeat(64);
	add('pins', 1, 'Pier', { area: 'home', picture, x: '0', y: '0', width: '100', height: '80', order: '2' });
	add('pins', 2, 'Quote', { area: 'home', line: 'Slow down', why: 'It works', x: '200', y: '-50', width: '100', height: '50', order: '1' });
	add('pins', 3, 'Page', { url: 'https://pier.example/' });
	const { nodes } = toCanvas(readAllShared(db, 'pins'));
	expect(nodes[0]).toEqual({ id: 'area-home', type: 'group', label: 'home', x: -40, y: -90, width: 380, height: 210 });
	expect(nodes.slice(1)).toEqual([
		{ id: idOf(3), type: 'link', url: 'https://pier.example/', x: -40, y: 160, width: 320, height: 240 },
		{ id: idOf(2), type: 'text', text: 'Slow down\n\nIt works', x: 200, y: -50, width: 100, height: 50 },
		{ id: idOf(1), type: 'file', file: `pictures/${picture}.jpg`, x: 0, y: 0, width: 100, height: 80 }
	]);
	expect(toCanvas([])).toEqual({ nodes: [], edges: [] });
	expect(exportLife(db).pictures).toEqual([picture]);
});
