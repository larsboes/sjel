import { Database } from 'bun:sqlite';
import { beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { blocksOf, inApp, spansOf, tick } from '#lib/note/note.js';
import { migrate } from '../database.js';
import { changeRecords, createRecord, undoChange } from '../records/edit.js';
import { records } from '../records/migrations.js';
import { moveRecords, parseRecordMove } from '../records/owner.js';
import { readShared } from '../records/store.js';
import { today } from '../../../routes/api/today/today.js';
import { notePlan, projectOf } from './notes.js';
import { SnapshotStore } from './snapshots.js';
import { closedTasks, priorities, recordTasks, task, ideas } from './tasks.js';
import { loadAll } from './views.js';

const NOW = Date.parse('2030-01-05T12:00:00Z');
const id = (n: number) => `${String(n).repeat(8)}-1111-4111-8111-111111111111`;
let db: Database;
const add = (n: number, name: string, values: object = {}) => createRecord(db, 'tasks', 'me', { id: id(n), name, values: { ...values }, text: '' });
const set = (n: number, status: string) => changeRecords(db, 'tasks', 'me', [{ id: id(n), revision: readShared(db, 'tasks', id(n))!.revision, values: { status } }]);
beforeEach(() => {
	db = new Database(':memory:', { strict: true });
	migrate(db, [records]);
});

test('tasks of the app and of the vault stand in one order', () => {
	add(1, 'Later', { project: 'Shed' });
	add(2, 'Missed', { project: 'Shed', due: '2030-01-04', priority: 'later' });
	add(3, 'First', { project: 'Garden', priority: 'now', status: 'doing' });
	const note = task({ path: 'Projects/Home/Garden/Tasks/Water.md', priority: 2, doing: false, due: null }, '');
	const rows = priorities([note, ...recordTasks(db)], NOW);
	expect(rows.map((r) => r.title)).toEqual(['Missed', 'First', 'Water', 'Later']);
	expect(rows.map((r) => !!r.record)).toEqual([true, true, false, true]);
	const plan = (name: string) => notePlan([], [note, ...recordTasks(db)], projectOf({ id: name, record: '', vault: '', status: 'active', priority: null, next: '', summary: '', body: '' }), NOW).tasks.map((t) => t.title);
	expect(plan('Projects/Home/Garden/Garden')).toEqual(['First', 'Water']);
	expect(plan('Workshop/Shed')).toEqual(['Missed', 'Later']);
});

test('a finished task leaves the list, and undo brings it back', () => {
	add(1, 'Paint');
	add(2, 'Paint');
	const { batch } = set(1, 'done');
	set(2, 'cancelled');
	expect(recordTasks(db)).toEqual([]);
	expect(closedTasks(db, 9).map((t) => [t.href, t.status])).toEqual([[`/tasks/${id(2)}`, 'cancelled'], [`/tasks/${id(1)}`, 'done']]);
	expect(undoChange(db, 'me', batch)).toEqual({ undone: 1, kept: 0 });
	expect(recordTasks(db).map((t) => t.href)).toEqual([`/tasks/${id(1)}`]);
	expect(() => moveRecords(db, 'tasks', parseRecordMove({ owner: 'vault', write: true }), () => '')).toThrow('always owns');
});

test('the phone gets the tasks of the app with whole addresses, also without a snapshot of the vault', () => {
	const folder = mkdtempSync(join(tmpdir(), 'sjel-tasks-'));
	try {
		add(1, 'Paint', { project: 'Shed', due: '2030-01-05' });
		const store = new SnapshotStore(folder);
		const feed = (own = recordTasks(db, 'https://node.example')) => today({ now: NOW, snapshots: loadAll(store, own), answered: () => undefined, health: null, calendar: null }).tasks;
		expect(feed()).toMatchObject({ state: 'old', count: 1, items: [{ title: 'Paint', project: 'Shed', url: `https://node.example/tasks/${id(1)}`, due: '2030-01-05', doing: false }] });
		expect(feed([])).toMatchObject({ state: 'missing', items: null });
	} finally {
		rmSync(folder, { recursive: true });
	}
});

test('a task links to notes and pages, and to nothing else inside', () => {
	const hrefs = spansOf('[a](obsidian://open?vault=V) [b](/tasks/1) [c](//other.example) [d](javascript:x) [e](https://f.example)', inApp).map((s) => s.href).filter(Boolean);
	expect(hrefs).toEqual(['obsidian://open?vault=V', '/tasks/1', 'https://f.example']);
});

test('a tick changes only its own line', () => {
	const text = 'Intro\n\n- [ ] One [ ]\n1. [x] Two\n- Three';
	const lines = blocksOf(text).flatMap((b) => (b.type === 'list' ? b.items.map((i) => i.line) : []));
	expect(lines).toEqual([2, 3, undefined]);
	expect(tick(text, 2, true)).toBe('Intro\n\n- [x] One [ ]\n1. [x] Two\n- Three');
	expect(tick(text, 3, false)).toBe('Intro\n\n- [ ] One [ ]\n1. [ ] Two\n- Three');
});

test('an idea is no open task until it becomes one', () => {
	add(8, 'Folding shelf', { status: 'idea', project: 'Home' });
	expect(ideas(db)).toMatchObject([{ id: id(8), title: 'Folding shelf', project: 'Home', href: `/tasks/${id(8)}` }]);
	expect(recordTasks(db).some((task) => task.title === 'Folding shelf')).toBe(false);
	set(8, 'open');
	expect(ideas(db)).toEqual([]);
	expect(recordTasks(db).some((task) => task.title === 'Folding shelf')).toBe(true);
});

test('a callout keeps its title, its list and the lines of its boxes', () => {
	const text = 'Start\n\n> [!tip]- What *worked*\n> Rest\n> - [ ] Swim\n\n---\n\n> Quoted<br>twice\n\n2 * 3 * 4';
	const blocks = blocksOf(text);
	expect(blocks.map(({ type }) => type)).toEqual(['text', 'quote', 'rule', 'quote', 'text']);
	expect(blocks[1]).toMatchObject({ title: [{ text: 'What ' }, { text: 'worked', style: 'em' }], blocks: [{ type: 'text' }, { type: 'list', items: [{ line: 4 }] }] });
	expect(tick(text, 4, true)).toContain('> - [x] Swim');
	expect(blocks[3]).toMatchObject({ title: [], blocks: [{ spans: [{ text: 'Quoted\ntwice' }] }] });
	expect(blocks[4]).toMatchObject({ spans: [{ text: '2 * 3 * 4' }] });
	expect(blocksOf('> [!note]')).toMatchObject([{ type: 'quote', title: [{ text: 'Note' }], blocks: [] }]);
});
