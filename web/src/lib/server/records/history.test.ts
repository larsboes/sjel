import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { answers } from '../answers/migrations.js';
import { migrate, openDatabase } from '../database.js';
import { finance } from '../finance/migrations.js';
import { gear } from '../gear/migrations.js';
import { projects } from '../projects/migrations.js';
import { records } from './migrations.js';
import { rooms } from '../rooms/migrations.js';
import { settings } from '../settings/migrations.js';
import { trips } from '../trips/migrations.js';
import { historyOf } from './history.js';

let folder: string;
beforeEach(() => (folder = mkdtempSync(join(tmpdir(), 'sjel-history-'))));
afterEach(() => rmSync(folder, { recursive: true }));

test('history merges record changes and links while hiding people globally', () => {
	const db = openDatabase(join(folder, 'sjel.sqlite'));
	migrate(db, [records, trips, gear, rooms, settings, answers, projects, finance]);

	db.query(
		`insert into record_changes (batch, kind, record_id, changed_at, login, before, revision_after)
		 values ('b1', 'tasks', 't1', '2027-01-01T10:00:00Z', 'owner', null, 'h1'),
		        ('b2', 'people', 'p1', '2027-01-01T11:00:00Z', 'owner', null, 'h2')`
	).run();
	db.query(
		`insert into explore_changes (source, target, relation, active, changed_at, login)
		 values ('trip:a', 'place:b', 'visit', 1, '2027-01-01T10:30:00Z', 'owner'),
		        ('trip:a', 'person:p1', 'companion', 1, '2027-01-01T12:00:00Z', 'owner')`
	).run();

	const global = historyOf(db, { limit: 10 });
	expect(global.map((item) => item.id)).toEqual(['lnk:1', 'rec:1']);

	const personOnly = historyOf(db, { kind: 'people', id: 'p1', includePeople: true, limit: 10 });
	expect(personOnly.map((item) => item.id)).toEqual(['lnk:2', 'rec:2']);

	const taskOnly = historyOf(db, { kind: 'tasks', id: 't1', limit: 10 });
	expect(taskOnly).toMatchObject([{ type: 'record', batch: 'b1', action: 'added', canUndo: true }]);
	db.close();
});
