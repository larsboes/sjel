import { expect, test } from 'bun:test';
import { bundle } from '../../../test/fixtures.js';
import { openDatabase, migrate } from './database.js';
import { saveIdea } from './finance/ideas.js';
import { finance } from './finance/migrations.js';
import { recordTasks, task } from './overview/tasks.js';
import { createRecord } from './records/edit.js';
import { importBundle, parseBundle } from './records/import.js';
import { records } from './records/migrations.js';
import { rooms } from './rooms/migrations.js';
import { searchIndex } from './search.js';
import { trips } from './trips/migrations.js';

test('a new item and a new wish are offered only when the app owns the items', () => {
	const db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, finance]);
	importBundle(db, parseBundle(bundle()), () => {});
	const offers = () => searchIndex(db, { stack: null, stars: null, decisions: null }).flatMap(({ kind, title, href }) => (kind === 'action' && href.startsWith('/gear') ? [[title, href]] : []));
	expect(offers()).toEqual([]);
	db.run("update record_owners set owner = 'app' where kind = 'items'");
	expect(offers()).toEqual([['New item', '/gear#new'], ['New wish', '/gear/wishlist#new']]);
});

test('the search finds goals, open tasks and ideas by name, and leaves out what is closed', () => {
	const db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, finance]);
	let made = 0;
	const idOf = (n: number) => `77777777-0000-4000-8000-${String(n).padStart(12, '0')}`;
	const add = (kind: 'tasks' | 'goals', name: string, values: Record<string, unknown>) => createRecord(db, kind, 'test', { id: idOf(++made), name, values, text: '' });
	add('goals', 'Cross the ridge', { area: 'Outdoors', by: '2031' });
	add('goals', 'Old plan', { status: 'dropped' });
	add('goals', 'First poster', { status: 'done' });
	add('tasks', 'Ask Robin', { project: 'Ridge', due: '2031-03-04' });
	add('tasks', 'Fold the map', { status: 'idea' });
	add('tasks', 'Sent form', { status: 'done' });
	add('tasks', 'Not needed', { status: 'cancelled' });
	const note = task({ path: 'Projects/Garden/Tasks/Sow.md', priority: 1, doing: false, due: null }, 'note');
	const found = searchIndex(db, { stack: null, stars: null, decisions: null, tasks: { tasks: [note, ...recordTasks(db)] } }).filter(({ kind }) => kind === 'goal' || kind === 'task');
	expect(found.map(({ kind, title, detail, href }) => [kind, title, detail, href])).toEqual([
		['goal', 'Cross the ridge', 'Outdoors · 2031', `/life/goals/${idOf(1)}`],
		['goal', 'First poster', 'Done', `/life/goals/${idOf(3)}`],
		['task', 'Sow', 'Garden', note.href],
		['task', 'Ask Robin', 'Ridge · Tue 4 Mar 2031', `/tasks/${idOf(4)}`],
		['task', 'Fold the map', 'Idea', `/tasks/${idOf(5)}`]
	]);
});

test('the search finds an investment idea by its words and leads to its card', () => {
	const db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, finance]);
	const id = '77777777-0000-4000-8000-000000000001';
	saveIdea(db, 'test', { id, revision: null, idea: { name: 'Invented harbours', state: 'rejected', against: 'Too many ships' } });
	const found = searchIndex(db, { stack: null, stars: null, decisions: null }).filter(({ kind }) => kind === 'idea');
	expect(found).toEqual([{ kind: 'idea', title: 'Invented harbours', detail: 'Rejected', more: ' Too many ships', href: `/finance/investments#idea-${id}` }]);
});

test('the search finds applications and books', () => {
	const db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, finance]);
	const id = 'aaaaaaaa-0000-4000-8000-000000000001';
	createRecord(db, 'applications', 'test', { id, name: 'Summer school', values: { kind: 'programme', provider: 'Tide Lab' }, text: '' });
	createRecord(db, 'books', 'test', { id, name: 'The Salt Road', values: { author: 'Ada Example', status: 'read' }, text: '' });
	const found = searchIndex(db, { stack: null, stars: null, decisions: null }).filter(({ kind }) => kind === 'application' || kind === 'book');
	expect(found).toEqual([
		{ kind: 'application', title: 'Summer school', detail: 'Idea · Programme · Tide Lab', href: `/applications/${id}` },
		{ kind: 'book', title: 'The Salt Road', detail: 'Read · Ada Example', href: `/books/${id}` }
	]);
});
