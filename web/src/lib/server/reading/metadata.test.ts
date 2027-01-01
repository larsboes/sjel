import { expect, test } from 'bun:test';
import { migrate, openDatabase } from '../database.js';
import { records } from '../records/migrations.js';
import { changeRecords, createRecord } from '../records/edit.js';
import { readingRows } from '../records/reading.js';
import { askForDetails, metadata, putDetails, requests } from './metadata.js';

test('only an explicit and current request for a repository goes to the Mac, with a retry after failure', () => {
	const db = openDatabase(':memory:');
	try {
		migrate(db, [records]);
		const id = crypto.randomUUID();
		const key = 'github:example/alpha';
		const blocked = new Set<string>();
		createRecord(db, 'reading', 'demo', { id, name: 'Private title', text: '', values: { url: 'https://github.com/example/alpha?utm_source=a', reason: 'Private reason' } });
		const { revision } = readingRows(db)[0]!;
		expect(requests(db, blocked)).toEqual([]);
		expect(() => askForDetails(db, { id, revision: 'old' }, blocked)).toThrow('changed');
		const ask = () => askForDetails(db, { id, revision }, blocked);
		blocked.add(key);
		expect(ask).toThrow('private');
		blocked.clear();
		ask();
		const first = requests(db, blocked)[0]!;
		ask();
		expect(requests(db, blocked)).toEqual([{ key, request: first.request }]);
		putDetails(db, { ...first, info: null });
		expect(metadata(db).get(key)?.failed).toBe(true);
		ask();
		expect(() => putDetails(db, { ...first, info: null })).toThrow('waiting');
		const info = { description: 'Library', language: 'C', license: '', topics: ['design'], pushed_at: '', archived: false };
		putDetails(db, { ...requests(db, blocked)[0], info });
		expect(metadata(db).get(key)?.info).toMatchObject(info);
		expect(requests(db, blocked)).toEqual([]);
		ask();
		changeRecords(db, 'reading', 'demo', [{ id, revision, values: { status: 'dismissed' } }]);
		expect(requests(db, blocked)).toEqual([]);
	} finally {
		db.close();
	}
});
