import { afterEach, beforeEach, expect, test } from 'bun:test';
import type { Database } from 'bun:sqlite';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { isLoose, readingGroup, readingLink, readingTitle } from '#lib/reading.js';
import { backupDatabase, migrate, openDatabase } from '../database.js';
import { act } from './actions.js';
import { changeRecords, createRecord, deleteRecord, undoChange } from './edit.js';
import { records } from './migrations.js';
import { readingRows } from './reading.js';
import { readAllShared } from './store.js';

const login = 'me@example.com';
const url = 'https://github.com/Sample/Ink.git/';
const name = 'Ink | #1';
const saved = { id: crypto.randomUUID(), name, values: { url, source: 'iPhone', reason: 'Edit a picture' }, text: '' };
let db: Database;
let folder: string;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-reading-'));
	db = openDatabase(join(folder, 'sjel.sqlite'));
	migrate(db, [records]);
});
afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});
const add = (values: Record<string, unknown>, id: string = crypto.randomUUID()) => createRecord(db, 'reading', login, { id, name, values, text: '' });
const current = () => readingRows(db)[0]!;
const edit = (values: Record<string, unknown>) => changeRecords(db, 'reading', login, [{ id: current().id, revision: current().revision, values }]);

test('repository and paper identity preserves the submitted URL and keeps subpages separate', () => {
	const key = (address: string) => readingLink(address)?.key;
	expect(key(url)).toBe('github:sample/ink');
	expect(key('https://github.com/sample/ink?utm_medium=share')).toBe(key(url));
	for (const suffix of ['issues/1', 'releases/tag/1', 'blob/main/file'])
		expect(readingLink('https://github.com/sample/ink/' + suffix)?.kind).toBe('article');
	for (const link of ['https://arxiv.org/abs/2202.12345v1', 'https://arxiv.org/pdf/2202.12345v2.pdf', 'https://doi.org/10.48550/arXiv.2202.12345'])
		expect(readingLink(link)).toEqual({ key: 'arxiv:2202.12345', url: link, kind: 'paper' });
	expect(key('https://arxiv.org/pdf/hep-th/9802109v2.pdf')).toBe('arxiv:hep-th/9802109');
	expect(key('https://dx.doi.org/10.1234/Case')).toBe('doi:10.1234/case');
	const blog = 'https://blog.example/art?utm_medium=x&part=1&fbclid=z&part=2#images';
	expect(readingLink(blog)).toEqual({ key: 'url:https://blog.example/art?part=1&part=2#images', url: blog, kind: 'article' });
	expect(key('https://blog.example/?q=a%20b')).toBe(key('https://blog.example/?q=a+b&utm_source=news'));
});

test('a native URL without a title has a short label and keeps the original address', () => {
	const address = url + '?utm_source=extra';
	createRecord(db, 'reading', login, { ...saved, name: address, values: { url: address } });
	expect(current()).toMatchObject({ name: 'sample/ink', fields: { url: address } });
});

test('both preview and write refuse credentials, signatures and local destinations', () => {
	for (const link of ['not a link', 'file:///a', 'http://localhost/a', 'http://[::1]', 'http://127.1/', 'https://one.internal/', 'https://a:b@host.example', url + '?X-Amz-Signature=x', url + '#access_token=x']) {
		expect(readingLink(link)).toBeNull();
		expect(() => add({ url: link })).toThrow();
	}
	expect(() => add({ url, key: 'fake' })).toThrow();
	expect(() => add({ url, source: 'Feed' })).toThrow();
	expect(readingRows(db)).toEqual([]);
});

test('two devices and an offline retry share one entry without overwriting the review', () => {
	const first = add(saved.values, saved.id);
	expect(first).toMatchObject({ known: false, name, id: saved.id });
	const dismissed = edit({ status: 'dismissed' });
	const desktop = { url: 'https://github.com/sample/ink', source: 'Mac', reason: 'Compare formats' };
	const second = add(desktop);
	expect(second).toMatchObject({ id: saved.id, name, known: true });
	const item = current();
	expect(item.fields).toMatchObject({ ...saved.values, source: 'Mac', key: 'github:sample/ink', kind: 'tool', status: 'dismissed' });
	expect(item.fields.captures.map((item) => item.reason)).toEqual(['Edit a picture', 'Compare formats']);
	expect(add(saved.values, saved.id)).toEqual({ ...second, batch: '' });
	expect(() => add(desktop, saved.id)).toThrow();
	expect(() => add({ url: 'https://other.example/' }, item.fields.captures[1]!.id)).toThrow();
	expect(() => edit({ url: 'https://different.example/' })).toThrow();
	expect(() => edit({ captures: [] })).toThrow();
	expect(() => edit({ status: 'changed' })).toThrow();
	expect(readingRows(db)).toEqual([item]);
	expect(undoChange(db, login, dismissed.batch).kept).toBe(1);
	expect(undoChange(db, login, second.batch).undone).toBe(1);
	expect(current().fields.captures).toHaveLength(1);
	expect(undoChange(db, login, dismissed.batch).undone).toBe(1);
	expect(current().fields.status).toBe('unread');
	expect(undoChange(db, login, first.batch).undone).toBe(1);
	expect(readingRows(db)).toEqual([]);
});

test('an entry seen again in its feed keeps its state and joins a later manual save', () => {
	const entry = { url, source: 'Feed', feed_id: 'papers', entry_id: 'abc' };
	const context = { db, login, people: false, graph: () => { throw new Error('No graph needed'); } };
	const input = { kind: 'reading', id: crypto.randomUUID(), values: { ...entry, name }, preview: false };
	expect(act(context, 'create', input).changes).toHaveLength(1);
	edit({ status: 'dismissed' });
	expect(act(context, 'create', { ...input, values: { ...entry, name: 'Updated title' } }).changes).toHaveLength(0);
	expect(() => act(context, 'change', { ...input, revision: current().revision, values: { source: 'Mac' } })).toThrow();
	expect(add(entry).batch).toBe('');
	expect(() => add({ ...entry, url: 'https://other.example/' })).toThrow();
	add(saved.values, saved.id);
	expect(current().fields).toMatchObject({ status: 'dismissed', source: 'iPhone' });
	expect(current().fields.captures.map((c) => c.source)).toEqual(['Feed', 'iPhone']);
});

test('a project source survives retries and never replaces an existing decision or reason', () => {
	const commit_url = 'https://github.com/sample/list/commit/' + 'a'.repeat(40);
	const entry = { url, source: 'Feed', feed_id: 'tools', entry_id: 'abc', commit_url };
	const first = add(saved.values);
	edit({ status: 'kept' });
	for (const values of [{ url, commit_url }, { ...entry, url: 'https://example.org' }, { ...entry, commit_url: commit_url + '?token=private' }])
		expect(() => add(values)).toThrow();
	expect(add(entry).id).toBe(first.id);
	expect(add(entry).batch).toBe('');
	expect(current().fields).toMatchObject({ status: 'kept', reason: saved.values.reason });
	expect(current().fields.captures.map((c) => c.commit_url)).toEqual([undefined, commit_url]);
	expect(() => edit({ commit_url })).toThrow();
});

test('the shell action previews, creates, exports and restores a link with all its sources and undo history', () => {
	const context = { db, login, people: false, graph: () => { throw new Error('No graph needed'); } };
	const input = { kind: 'reading', id: saved.id, values: { url, name, reason: 'A project' } };
	expect(act(context, 'create', input).changes).toHaveLength(1);
	expect(readingRows(db)).toHaveLength(0);
	const first = act(context, 'create', { ...input, preview: false });
	const second = add(saved.values);
	const edited = changeRecords(db, 'reading', login, [{ id: saved.id, revision: second.revision, name: 'New', text: 'Notes', values: { status: 'kept', reason: 'New reason' } }]);
	expect(current()).toMatchObject({ name: 'New', text: 'Notes', fields: { reason: 'New reason', status: 'kept' } });
	expect(() => deleteRecord(db, 'reading', login, saved.id, first.revision as string)).toThrow();
	const exported = JSON.parse(JSON.stringify(readAllShared(db, 'reading')));
	const target = join(folder, 'backup.sqlite');
	backupDatabase(db, target);
	const copy = openDatabase(target);
	try {
		expect(readingRows(copy)).toEqual(exported);
		expect(undoChange(copy, login, edited.batch).undone).toBe(1);
		expect(readingRows(copy)[0]!.fields.reason).toBe('A project');
	} finally {
		copy.close();
	}
	const remove = () => deleteRecord(db, 'reading', login, saved.id, current().revision);
	expect(undoChange(db, login, remove().batch).undone).toBe(1);
	expect(readingRows(db)).toEqual(exported);
	const deletion = remove();
	add({ url });
	expect(undoChange(db, login, deletion.batch).kept).toBe(1);
	expect(readingRows(db)).toHaveLength(1);
});

test('a Reel has one identity, and a bookmark stays one until I save the link in another way', () => {
	const reel = 'https://www.instagram.com/reel/Example-01_/';
	for (const address of [reel, 'https://instagram.com/reels/Example-01_?igsh=abc', 'https://www.instagram.com/some.body/p/Example-01_/'])
		expect(readingLink(address)).toEqual({ url: address, kind: 'reel', key: 'instagram:Example-01_' });
	expect(readingTitle(readingLink(reel)!)).toBe('Reel Example-01_');
	expect(readingLink('https://www.instagram.com/some.body/')?.kind).toBe('article');

	add({ url: reel, source: 'iPhone', saved_at: '2026-01-02' });
	expect(current().fields).toMatchObject({ saved_at: '2026-01-02T00:00:00.000Z', status: 'unread' });
	expect([readingGroup(current().fields), isLoose(current().fields)]).toEqual(['reels', true]);
	edit({ status: 'kept' });
	expect(isLoose(current().fields)).toBe(false);

	const page = 'https://blog.example/knots';
	const id = crypto.randomUUID();
	add({ url: page, source: 'Bookmarks', saved_at: '2026-01-02' }, id);
	const found = () => readingRows(db).find((r) => r.fields.url === page)!.fields;
	expect(readingGroup(found())).toBe('bookmarks');
	// The same import again changes nothing.
	expect(add({ url: page, source: 'Bookmarks', saved_at: '2026-01-02' }, id)).toMatchObject({ known: true, batch: '' });
	add({ url: page, source: 'Mac' });
	expect([readingGroup(found()), found().captures.length]).toEqual(['links', 2]);
	for (const saved_at of ['2999-01-01', 'yesterday', 5]) expect(() => add({ url: 'https://blog.example/other', saved_at })).toThrow('date');
});
