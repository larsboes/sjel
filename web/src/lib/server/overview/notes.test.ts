import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { foldersOf, projectHeaders, projectNotes } from '../../../../notes.js';
import { noteGroups, notePlan, projectOf } from './notes.js';
import { task } from './tasks.js';
import { SnapshotStore } from './snapshots.js';

let folder: string;
beforeEach(() => (folder = mkdtempSync(join(tmpdir(), 'sjel-notes-'))));
afterEach(() => rmSync(folder, { recursive: true }));

const put = (path: string, header: string, body = '') => {
	const file = join(folder, path);
	mkdirSync(dirname(file), { recursive: true });
	writeFileSync(file, `---\n${header}\n---\n${body}`);
};
function filled() {
	mkdirSync(join(folder, 'Den/.obsidian'), { recursive: true });
	put('Den/Projects/Home/Home.md', 'type: project\nstatus: active\npriority: 1\nnext: "Paint [[Garden|the shed]]"', '# Home\n\nSee [[Garden]], [[Old barn]], [x](file:///etc) and [y](javascript:alert).\n\n1. [x] Buy paint\n2. [ ] Paint\n   twice\n\n```dataview\nLIST\n```\n');
	put('Den/Projects/Home/Garden/Garden.md', 'type: project\nstatus: idea');
	put('Den/Projects/Home/Pond.md', 'type: project\nnext: "[Look](obsidian://open?vault=Den) at [[#Fish]]"');
	put('Den/Projects/Home/Done.md', 'type: project\nstatus: done');
	put('Den/Projects/Home/Notes.md', 'type: reference');
	put('Den/Projects/Home/Sources/Copy.md', 'type: project');
	put('Den/Projects/Credentials/Key.md', 'type: project');
	put('work/Bench.md', 'type: workstream\npriority: 2', 'See [the pond](../Pond.md).');
	return projectNotes([['Projects', join(folder, 'Den/Projects')], ['Workshop', join(folder, 'work')]]);
}
const tasks = [task({ path: 'Projects/Home/Tasks/Brush.md', priority: 1, doing: false, due: '2030-01-01' }, '')];
const NOW = Date.parse('2030-01-05T12:00:00Z');

test('only open projects are read, and a copy of another version is refused', () => {
	const data = filled();
	expect(data.notes.map((n) => n.id).sort()).toEqual(['Projects/Home/Garden/Garden', 'Projects/Home/Home', 'Projects/Home/Pond', 'Workshop/Bench']);
	expect(data.notes.map((n) => n.vault).sort()).toEqual(['', 'Den', 'Den', 'Den']);
	const store = new SnapshotStore(folder);
	const save = (notes: object[]) => store.put('notes', new TextEncoder().encode(JSON.stringify({ ...data, notes })));
	save(data.notes);
	for (const id of ['Alone', 'A/../B', 'A/Credentials/B']) expect(() => save([{ ...data.notes[0], id }])).toThrow();
	expect(store.get('notes')).toMatchObject({ state: 'ok', data: { notes: data.notes } });
});

test('the headers keep each value, and name the closed projects too', () => {
	put('work/Boat.md', 'type: project\nstatus: dropped\npriority: 4\ndue: 2030-02-01\nsources: [a]');
	const { projects } = projectHeaders([['Workshop', join(folder, 'work')]]);
	expect(projects).toEqual([{ id: 'Workshop/Boat', file: join(folder, 'work', 'Boat.md'), vault: '', closed: true, fields: { type: 'project', status: 'dropped', priority: 4, due: '2030-02-01', sources: ['a'] } }]);
});

test('a wrong header names its note, and a wrong setting is refused', () => {
	put('work/Bench.md', 'type: [');
	expect(() => projectNotes([['Workshop', join(folder, 'work')]])).toThrow('Workshop/Bench.md');
	expect(foldersOf('Workshop = ~/some work\n\n')).toEqual([['Workshop', join(homedir(), 'some work')]]);
	expect(() => foldersOf('/no/name')).toThrow();
});

test('the main note leads its group, and ideas come later', () => {
	const [home, workshop] = noteGroups(filled().notes.map((n) => projectOf({ ...n, record: '' })), tasks, NOW);
	expect(home).toMatchObject({ name: 'Home', main: { name: 'Home', next: 'Paint the shed', tasks: 1, overdue: 1 }, active: [{ name: 'Pond', next: 'Look at Fish' }], later: [{ name: 'Garden', status: 'idea' }] });
	expect(workshop).toMatchObject({ name: 'Workshop', main: null, active: [{ name: 'Bench' }] });
});

test('a note opens with its tasks, and its links lead only to safe places', () => {
	const notes = filled().notes.map((n) => projectOf({ ...n, record: '' }));
	const open = (id: string) => notePlan(notes, tasks, notes.find((n) => n.id === id)!, NOW);
	const plan = open('Projects/Home/Home');
	expect(plan.tasks.map((t) => t.title)).toEqual(['Brush']);
	expect(plan.inside.map((p) => p.name)).toEqual(['Garden', 'Pond']);
	const [text, list, ...rest] = plan.blocks;
	expect(rest).toEqual([]);
	expect(text!.type === 'text' && text!.spans.filter((s) => s.href)).toEqual([
		{ text: 'Garden', style: 'link', href: '/projects/plan/Projects/Home/Garden/Garden' },
		{ text: 'Old barn', style: 'link', href: 'obsidian://open?vault=Den&file=Old%20barn' }
	]);
	expect(list).toMatchObject({ type: 'list', items: [{ mark: '1.', done: true }, { mark: '2.', done: false, spans: [{ text: 'Paint' }, { text: ' ' }, { text: 'twice' }] }] });
	expect(open('Workshop/Bench')).toMatchObject({ obsidian: '', blocks: [{ spans: [{ text: 'See ' }, { text: 'the pond' }, { text: '.' }] }] });
});
