import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join as path } from 'node:path';
import { stack, stars } from '../../../../test/fixtures.js';
import { migrate, openDatabase } from '../database.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { projects } from '../projects/migrations.js';
import { createRecord } from '../records/edit.js';
import { records } from '../records/migrations.js';
import { rooms } from '../rooms/migrations.js';
import { trips } from '../trips/migrations.js';
import { kindLinks } from './kind-links.js';

let folder: string;
let store: SnapshotStore;
let db: ReturnType<typeof openDatabase>;

beforeEach(() => {
	folder = mkdtempSync(path(tmpdir(), 'corr-'));
	store = new SnapshotStore(folder);
	db = openDatabase(':memory:');
	migrate(db, [records, trips, rooms, projects]);
	store.put('stack', Buffer.from(JSON.stringify(stack)));
	store.put('stars', Buffer.from(JSON.stringify(stars)));
	createRecord(db, 'goals', 'demo', { id: '55555555-0000-4000-8000-000000000001', name: 'Ship', values: {}, text: '' });
	createRecord(db, 'tasks', 'demo', {
		id: '66666666-0000-4000-8000-000000000001',
		name: 'Wire it',
		values: { goal: '55555555-0000-4000-8000-000000000001' },
		text: ''
	});
});

afterEach(() => {
	db.close();
	rmSync(folder, { recursive: true });
});

test('counts the links of each pair of kinds, and nothing about people', () => {
	const result = kindLinks(db, store);
	expect(result.kinds.some((k) => k.id === 'person')).toBe(false);
	expect(result.cells.find((c) => c.from === 'task' && c.to === 'goal')).toMatchObject({ live: 1, status: 'connected' });
	expect(result.stats.gaps).toBeGreaterThan(0);
	expect(result.stats.activeLinks).toBeGreaterThan(0);
});
