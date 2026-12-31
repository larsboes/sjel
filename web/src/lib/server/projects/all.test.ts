import type { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { tmpdir } from 'node:os';
import { migrate, openDatabase } from '../database.js';
import { life } from '../explore/data.js';
import { goalMarks, goalPage, nextOfFocus } from '../life/views.js';
import { noteGroups, notePlan } from '../overview/notes.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { changeRecords, createRecord, undoChange } from '../records/edit.js';
import type { RecordKind } from '../records/fields.js';
import { records } from '../records/migrations.js';
import { readShared } from '../records/store.js';
import { rooms } from '../rooms/migrations.js';
import { trips } from '../trips/migrations.js';
import { projectForm, projectsOf } from './all.js';
import { projects } from './migrations.js';
import { giveStep } from './next.js';

const ME = 'me@example.com';
const idOf = (n: number) => `${String(n).repeat(8)}-1111-4111-8111-111111111111`;
const note = (id: string, more: object = {}) => ({ id, record: '', vault: '', status: 'active', priority: null, next: '', summary: '', body: '', ...more });
let db: Database;
beforeEach(() => {
	db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, projects]);
});
const add = (kind: RecordKind, n: number, name: string, values: Record<string, unknown> = {}) => createRecord(db, kind, ME, { id: idOf(n), name, values, text: '' });
const change = (kind: RecordKind, n: number, edit: { name?: string; values?: Record<string, unknown> }) =>
	changeRecords(db, kind, ME, [{ id: idOf(n), revision: readShared(db, kind, idOf(n))!.revision, ...edit }]);

test('a record has the state, its note has the text, and each can be alone', () => {
	add('projects', 1, 'Boat', { priority: '1', next: 'Sand it' });
	add('projects', 2, 'Kite', { status: 'waiting' });
	add('projects', 3, 'Old', { status: 'done' });
	const found = projectsOf(db, [
		note('Work/Hull', { record: idOf(1), status: 'idea', next: 'Ignored', body: 'Oak' }),
		note('Work/Shed', { status: 'idea', next: 'Look' }),
		note('Work/Gone', { record: idOf(9), next: 'Stay' })
	]);
	expect(found.map(({ name, href, status, next, body, closed, hasNote }) => [name, href, status, next, body, closed, hasNote])).toEqual([
		['Boat', `/projects/plan/${idOf(1)}`, 'active', 'Sand it', 'Oak', false, true],
		['Shed', '/projects/plan/Work/Shed', 'idea', 'Look', '', false, true],
		['Gone', '/projects/plan/Work/Gone', 'active', 'Stay', '', false, true],
		['Kite', `/projects/plan/${idOf(2)}`, 'waiting', '', '', false, false],
		['Old', `/projects/plan/${idOf(3)}`, 'done', '', '', true, false]
	]);
	const groups = noteGroups(found, [], 0);
	expect(groups.map(({ name, active, later }) => [name, active.map((r) => r.name), later.map((r) => r.name)])).toEqual([
		['Work', ['Boat', 'Gone'], ['Shed']],
		['Without a note', [], ['Kite', 'Old']]
	]);
	// The page passes a copy with the waiting text, and a project is not inside itself.
	const folder = projectsOf(db, [note('Work/Yard/Yard'), note('Work/Yard/Crane')]);
	expect(notePlan(folder, [], { ...folder[0]!, body: 'Changed' }, 0).inside.map(({ name }) => name)).toEqual(['Crane']);
	expect(() => giveStep(db, [note('Work/Hull', { record: idOf(1) })], { note: 'Work/Hull', was: '', next: 'New' })).toThrow('is a record now');
});

test('a goal shows its projects, gives them its picture, and Home takes their step when the goal has none', () => {
	const picture = 'e'.repeat(64);
	add('pins', 1, 'Pier', { picture });
	add('goals', 1, 'Sail', { focus: 'yes', pins: [idOf(1)] });
	add('goals', 2, 'Closed goal', { status: 'done' });
	add('projects', 1, 'Second', { goal: idOf(1), priority: '2', next: 'Later step' });
	add('projects', 2, 'First', { goal: idOf(1), priority: '1', next: 'Call the harbour' });
	const href = `/projects/plan/${idOf(2)}`;
	expect(goalPage(db, projectsOf(db, []), idOf(1))!.projects.map(({ name }) => name)).toEqual(['First', 'Second']);
	expect(goalMarks(db).pictures[href]).toBe(picture);
	expect(nextOfFocus(db)!.step).toEqual({ name: 'Call the harbour', href });
	add('tasks', 1, 'Own step', { goal: idOf(1) });
	expect(nextOfFocus(db)!.step.name).toBe('Own step');
	const options = () => projectForm(db, readShared(db, 'projects', idOf(1))!).find(({ name }) => name === 'goal') as { options?: { label: string }[] };
	expect(options().options!.map(({ label }) => label)).toEqual(['None', 'Sail']);
	change('projects', 1, { values: { goal: idOf(2) } });
	expect(options().options!.map(({ label }) => label)).toEqual(['None', 'Closed goal', 'Sail']);
});

test('a new name of a project goes into its tasks, and undo takes both back', () => {
	add('projects', 1, 'Boat');
	add('tasks', 1, 'Sand', { project: 'Boat' });
	add('tasks', 2, 'Other', { project: 'Boathouse' });
	const project = (n: number) => readShared(db, 'tasks', idOf(n))!.fields.project;
	const { batch } = change('projects', 1, { name: 'Ship' });
	expect([project(1), project(2)]).toEqual(['Ship', 'Boathouse']);
	undoChange(db, ME, batch);
	expect([readShared(db, 'projects', idOf(1))!.name, project(1)]).toEqual(['Boat', 'Boat']);
	add('projects', 2, 'Boat');
	change('projects', 2, { name: 'Twin' });
	expect(project(1)).toBe('Boat');
});

test('Explore joins a project with its goal and with the tasks that name it', () => {
	add('goals', 1, 'Sail');
	add('projects', 1, 'Boat', { goal: idOf(1) });
	add('tasks', 1, 'Sand', { project: 'Boat' });
	const { nodes, links } = life(db, new SnapshotStore(tmpdir()));
	expect(nodes.filter(({ kind }) => kind === 'project')).toMatchObject([{ id: 'project:Boat', href: `/projects/plan/${idOf(1)}` }]);
	expect(links.map(({ from, to, relation }) => [from, to, relation])).toEqual([
		[`task:${idOf(1)}`, 'project:Boat', 'project'],
		['project:Boat', `goal:${idOf(1)}`, 'goal']
	]);
});
