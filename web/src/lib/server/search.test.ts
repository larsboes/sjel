import { expect, test } from 'bun:test';
import { bundle } from '../../../test/fixtures.js';
import { openDatabase, migrate } from './database.js';
import { importBundle, parseBundle } from './records/import.js';
import { records } from './records/migrations.js';
import { rooms } from './rooms/migrations.js';
import { searchIndex } from './search.js';
import { trips } from './trips/migrations.js';

test('a new item and a new wish are offered only when the app owns the items', () => {
	const db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms]);
	importBundle(db, parseBundle(bundle()), () => {});
	const offers = () => searchIndex(db, { stack: null, stars: null, decisions: null }).flatMap(({ kind, title, href }) => (kind === 'action' && href.startsWith('/gear') ? [[title, href]] : []));
	expect(offers()).toEqual([]);
	db.run("update record_owners set owner = 'app' where kind = 'items'");
	expect(offers()).toEqual([['New item', '/gear#new'], ['New wish', '/gear/wishlist#new']]);
});
