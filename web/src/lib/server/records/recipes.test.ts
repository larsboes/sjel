import { expect, test } from 'bun:test';
import { recordList } from '#lib/records/list.js';
import { migrate, openDatabase } from '../database.js';
import { canEdit, changeRecords, createRecord, undoChange } from './edit.js';
import { records } from './migrations.js';
import { recipeSources, recordRows } from './pages.js';
import { readShared } from './store.js';

test('adding recipes preserves older records and keeps a recipe intact through a change and undo', () => {
	const db = openDatabase(':memory:');
	const id = '11111111-2222-4333-8444-555555555555';
	const at = records.migrations.findIndex((migration) => migration.name === 'recipes');
	expect(at).toBeGreaterThan(0);
	migrate(db, [{ ...records, migrations: records.migrations.slice(0, at) }]);
	createRecord(db, 'tasks', 'demo', { id, name: 'Buy carrots', values: {}, text: '' });
	const earlier = readShared(db, 'tasks', id);
	migrate(db, [records]);
	expect(migrate(db, [records])).toEqual([]);
	expect(readShared(db, 'tasks', id)).toEqual(earlier);
	expect(canEdit(db, 'recipes')).toBe(true);

	const values = { category: 'Soups', ingredients: '- Carrots\n- Onion', servings: '2', source: 'Test book', picture: 'a'.repeat(64) };
	const text = '1. Chop the vegetables.\n2. **Simmer** until soft.';
	const { revision } = createRecord(db, 'recipes', 'demo', { id, name: 'Carrot soup', values, text });
	const recipe = readShared(db, 'recipes', id);
	expect(recipe).toMatchObject({ fields: values, text });
	expect(recordList(recordRows(db, 'recipes'), 'onion simmer', 'Soups', 'name').rows.map((r) => r.id)).toEqual([id]);
	const { batch } = changeRecords(db, 'recipes', 'demo', [{ id, revision, values: { servings: '4' } }]);
	expect(readShared(db, 'recipes', id)).toMatchObject({ fields: { ...values, servings: '4' }, text });
	expect(() => changeRecords(db, 'recipes', 'demo', [{ id, revision, text: '' }])).toThrow();
	expect(undoChange(db, 'demo', batch)).toEqual({ undone: 1, kept: 0 });
	expect(readShared(db, 'recipes', id)).toEqual(recipe);
	db.close();
});

test('recipe sources open a vault file once and never invoke other actions', () => {
	const url = 'obsidian://open?vault=Example&file=Kitchen%2FRice';
	const link = '[Page](' + url + ')';
	expect(recipeSources(link + link + '[Other](obsidian://new?vault=Example&file=Other)')).toEqual([{ href: url, label: 'Page' }]);
	expect(recipeSources(link.replace('Rice', '..') + link.replace('open?', 'open?command=x&'))).toEqual([]);
});
