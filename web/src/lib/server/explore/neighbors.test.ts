import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { answers } from '../answers/migrations.js';
import { migrate, openDatabase } from '../database.js';
import { finance } from '../finance/migrations.js';
import { gear } from '../gear/migrations.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { projects } from '../projects/migrations.js';
import { records } from '../records/migrations.js';
import { rooms } from '../rooms/migrations.js';
import { settings } from '../settings/migrations.js';
import { trips } from '../trips/migrations.js';
import { recordContext } from './neighbors.js';

let folder: string;
beforeEach(() => (folder = mkdtempSync(join(tmpdir(), 'sjel-neighbors-'))));
afterEach(() => rmSync(folder, { recursive: true }));

test('recordContext builds breadcrumbs, ownership, edges, and hides people by default', () => {
	const db = openDatabase(join(folder, 'sjel.sqlite'));
	migrate(db, [records, trips, gear, rooms, settings, answers, projects, finance]);
	const snapshots = new SnapshotStore(folder);

	db.query(`insert into goals (id, source, name, fields, text, links, extra, hash, imported_at) values ('g1', 'g1', 'Learn Rust', '{}', '', '[]', '{}', 'h1', '')`).run();
	db.query(`insert into tasks (id, source, name, fields, text, links, extra, hash, imported_at) values ('t1', 't1', 'Read book', '{"goal":"g1"}', '', '[]', '{}', 'h2', '')`).run();
	db.query(`insert into people (id, source, name, fields, text, links, extra, hash, imported_at) values ('p1', 'p1', 'Example Person', '{}', '', '[]', '{}', 'h3', '')`).run();

	const ctx = recordContext(db, snapshots, 'task:t1', { recordKind: 'tasks', recordId: 't1' });
	expect(ctx.owner).toBe('app');
	expect(ctx.private).toBe(false);
	expect(ctx.breadcrumbs.map((c) => c.label)).toEqual(['Learn Rust', 'Read book']);
	expect(ctx.edges).toMatchObject([{ targetId: 'goal:g1', source: 'record' }]);
	expect(ctx.targets.some((t) => t.kind === 'person')).toBe(false);

	const personCtx = recordContext(db, snapshots, 'person:p1', { recordKind: 'people', recordId: 'p1', includePeople: true });
	expect(personCtx.private).toBe(true);
	expect(personCtx.linkOptions.some((o) => o.relation === 'introduced')).toBe(true);
	db.close();
});
