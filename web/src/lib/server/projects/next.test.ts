import { Database } from 'bun:sqlite';
import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { projectNotes, writeHeaders, writeSteps, writeTexts } from '../../../../notes.js';
import { migrate } from '../database.js';
import { projects } from './migrations.js';
import { giveStep, projectTexts, settleSteps, stepFor, waitingSteps, withSteps } from './next.js';

const id = 'Projects/Shed/Shed';
const note = { id, record: '', vault: '', status: 'active', priority: null, next: 'Paint', summary: '', body: '' };
let db: Database;
let folder: string;
beforeEach(() => {
	db = new Database(':memory:', { strict: true });
	migrate(db, [projects]);
	folder = mkdtempSync(join(tmpdir(), 'sjel-steps-'));
	mkdirSync(join(folder, 'Shed'));
});
afterEach(() => rmSync(folder, { recursive: true }));

const giveText = (...args: Parameters<typeof projectTexts.give>) => projectTexts.give(...args);
const waitingTexts = (of: Database) => projectTexts.waiting(of);
const textFor = (of: Database, id: string) => projectTexts.of(of, id);
const give = (next: string | null, was = 'Paint') => giveStep(db, [note], { note: id, was, next });
const status = (work: () => unknown) => {
	try {
		work();
	} catch (error) {
		return (error as { status: number }).status;
	}
	return 200;
};

test('a new step shows until the Mac wrote it, and can be taken back', () => {
	expect(status(() => give('Oil', 'Sand'))).toBe(409);
	expect(status(() => give('x'.repeat(501)))).toBe(422);
	expect(status(() => giveStep(db, [], { note: id, was: 'Paint', next: 'Oil' }))).toBe(409);
	expect(give('  Oil\nthe door ')).toEqual({ next: 'Oil the door' });
	expect(withSteps(db, [note])[0]!.next).toBe('Oil the door');
	expect(waitingSteps(db)).toEqual([{ note: id, was: 'Paint', next: 'Oil the door' }]);
	expect(give(null)).toEqual({ next: 'Paint' });
	expect(status(() => give(null))).toBe(409);
	give('Oil');
	give('Paint');
	expect(waitingSteps(db)).toEqual([]);
});

test('settling keeps a newer step, and a problem goes to the owner', () => {
	give('Oil');
	give('Sand');
	expect(settleSteps(db, { settled: [{ note: id, next: 'Oil' }] })).toEqual({ settled: 0 });
	settleSteps(db, { settled: [{ note: id, next: 'Sand', problem: 'It changed.' }] });
	expect(waitingSteps(db)).toEqual([]);
	expect(withSteps(db, [note])).toEqual([note]);
	expect(stepFor(db, note)).toEqual({ next: 'Sand', problem: 'It changed.' });
	give('Sand');
	expect(settleSteps(db, { settled: [{ note: id, next: 'Sand' }] })).toEqual({ settled: 1 });
	expect(stepFor(db, note)).toBeNull();
});

test('the Mac changes only the line of the step, and only when it is the one that the owner saw', () => {
	const file = join(folder, 'Shed/Shed.md');
	const write = (next: string, was = 'Paint', of = id) => writeSteps([['Projects', folder]], [{ note: of, was, next }]).settled[0]!.problem ?? '';
	const start = '---\ntype: project\nnext: "Paint" # soon\ntags: [a, b]\n---\n\nnext: stays\n---\nEnd\n';
	writeFileSync(file, start);
	expect(write('Say "hi": $& [[Door|it]] # 1')).toBe('');
	expect(readFileSync(file, 'utf8')).toBe(start.replace('"Paint" # soon', () => '"Say \\"hi\\": $& [[Door|it]] # 1"'));
	expect(projectNotes([['Projects', folder]]).notes[0]!.next).toBe('Say "hi": $& [[Door|it]] # 1');
	// The same step again is done. An older one is refused.
	expect(write('Say "hi": $& [[Door|it]] # 1')).toBe('');
	expect(write('Oil')).toBe('The note changed on the Mac.');

	const crlf = '---\r\ntype: project\r\n---\r\nText\r\n';
	writeFileSync(file, crlf);
	expect(write('Oil', '')).toBe('');
	expect(readFileSync(file, 'utf8')).toBe('---\r\ntype: project\r\nnext: "Oil"\r\n---\r\nText\r\n');

	const folded = '---\ntype: project\nnext: >-\n  Paint\nstatus: active\n---\n';
	writeFileSync(file, folded);
	expect(write('Oil')).toContain('only an editor');
	expect(readFileSync(file, 'utf8')).toBe(folded);
	expect(readdirSync(join(folder, 'Shed'))).toEqual(['Shed.md']);
});

test('the Mac writes nowhere else', () => {
	const outside = mkdtempSync(join(tmpdir(), 'sjel-outside-'));
	try {
		writeFileSync(join(outside, 'Note.md'), '---\nnext: Paint\n---\n');
		symlinkSync(outside, join(folder, 'Link'));
		for (const note of ['Projects/Link/Note', `Projects/../${outside.split('/').at(-1)}/Note`, 'Other/Shed/Shed', 'Projects/None', 'Projects'])
			expect(writeSteps([['Projects', folder]], [{ note, was: 'Paint', next: 'Oil' }]).settled[0]!.problem).toBe('The note is not there any more.');
		expect(readFileSync(join(outside, 'Note.md'), 'utf8')).toContain('Paint');
	} finally {
		rmSync(outside, { recursive: true });
	}
});

test('text and next step survive the same run, a lost reply and a later header change', () => {
	const file = join(folder, 'Shed/Shed.md');
	const header = '---\r\ntype: project\r\nnext: Paint\r\n---\r\n';
	writeFileSync(file, header);
	const folders: [string, string][] = [['Projects', folder]];
	const edit = { note: id, was: '', body: '## Plan\n\nBuy wood' };
	expect(status(() => giveText(db, [], edit))).toBe(409);
	expect(status(() => giveText(db, [note], { ...edit, was: 'Older' }))).toBe(409);
	expect(status(() => giveText(db, [note], { ...edit, body: ' ' }))).toBe(422);
	giveText(db, [note], edit);
	expect(status(() => giveText(db, [note], edit))).toBe(409);
	const changes = waitingTexts(db);
	expect(changes).toHaveLength(1);
	give('Sand');
	const steps = writeSteps(folders, waitingSteps(db));
	const texts = writeTexts(folders, changes);
	expect(texts[0]!.problem).toBeUndefined();
	expect(writeTexts(folders, changes)).toEqual(texts);
	expect(readFileSync(file, 'utf8')).toBe(header.replace('Paint', '"Sand"') + '## Plan\r\n\r\nBuy wood');
	expect(settleSteps(db, { ...steps, texts }).settled).toBe(2);
	expect(textFor(db, id)).toBeNull();
});

test('a concurrent change stays on disk and the submitted text stays available for review', () => {
	const file = join(folder, 'Shed/Shed.md');
	const changed = '---\ntype: workstream\n---\nNewer text\n';
	writeFileSync(file, changed);
	const edit = { note: id, was: '', body: 'Draft' };
	giveText(db, [note], edit);
	const changes = waitingTexts(db);
	const dismiss = { ...edit, body: null, dismiss: changes[0]!.id };
	expect(status(() => giveText(db, [], dismiss))).toBe(409);
	const texts = writeTexts([['Projects', folder]], changes);
	expect(texts[0]!.problem).toContain('changed');
	expect(readFileSync(file, 'utf8')).toBe(changed);
	settleSteps(db, { settled: [], texts });
	expect(waitingTexts(db)).toEqual([]);
	expect(textFor(db, id)?.body).toBe('Draft');
	giveText(db, [note], dismiss);
	giveText(db, [note], edit);
	expect(settleSteps(db, { settled: [], texts }).settled).toBe(0);
	mkdirSync(join(folder, '.obsidian'));
	expect(writeTexts([['Projects', folder]], changes)[0]!.problem).toContain('folders');
});

test('a move changes only its fields of the header, and never a note that somebody changed', () => {
	const file = join(folder, 'Shed', 'Shed.md');
	const move = (was: Record<string, unknown>) =>
		writeHeaders([['Projects', folder]], [{ note: id, was, set: { record: '7e1-a' }, remove: ['next', 'summary', 'status'] }]).problems;
	const was = { type: 'project', next: 'Paint', summary: 'Two lines\n', tags: ['a'] };
	const lines = ['---', 'type: project', '# Kept', 'next: Paint', 'summary: >', '  Two', '  lines', 'tags:', '- a', '---', 'next: in the text', ''];
	writeFileSync(file, lines.join('\r\n'));
	expect(move({ ...was, next: 'Older' })).toEqual([{ note: id, problem: 'The note changed on the Mac.' }]);
	expect(readFileSync(file, 'utf8')).toBe(lines.join('\r\n'));
	expect(move(was)).toEqual([]);
	const after = ['---', 'type: project', '# Kept', 'record: 7e1-a', 'tags:', '- a', '---', 'next: in the text', ''].join('\r\n');
	expect(readFileSync(file, 'utf8')).toBe(after);
	expect(move(was)).toEqual([]);
	// The hourly sync must not bring the field back.
	expect(writeSteps([['Projects', folder]], [{ note: id, was: '', next: 'Oil' }]).settled[0]!.problem).toContain('is a record now');
	writeFileSync(file, '---\n{type: project, next: Paint}\n---\n');
	expect(move({ type: 'project', next: 'Paint' })[0]!.problem).toContain('only an editor');
});
