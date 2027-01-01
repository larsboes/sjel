import type { Database } from 'bun:sqlite';
import { existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { dev } from '$app/env';
import { parseNames, type Allowed } from './access.js';
import { answers } from './answers/migrations.js';
import { backupDatabase, backupPath, migrate, openDatabase } from './database.js';
import { finance } from './finance/migrations.js';
import { gear } from './gear/migrations.js';
import { journal } from './journal/migrations.js';
import { NODE_MAPS_DIR } from './maps/files.js';
import { SnapshotStore } from './overview/snapshots.js';
import { projects } from './projects/migrations.js';
import { records } from './records/migrations.js';
import { settings } from './settings/migrations.js';
import { trips } from './trips/migrations.js';
import { rooms } from './rooms/migrations.js';

/** The areas with tables. To delete an area, remove its line here, its folder and its routes. */
const AREAS = [records, trips, gear, rooms, settings, answers, projects, finance, journal];
const NODE_DATA_DIR = '/var/lib/sjel-data/app';

type App = { dataDir: string; mapsDir: string; allowed: Allowed; db: Database; snapshots: SnapshotStore };
let app: App | undefined;

export function startApp(): void {
	// Without it the server would listen on a TCP port, where any local process can fake the login.
	if (!dev && !process.env.SOCKET_PATH)
		throw new Error('Set SOCKET_PATH. The app opens no TCP port.');
	// The socket and the data are never open to other accounts. A stricter umask of the service stays.
	process.umask(process.umask() | 0o007);
	const dataDir = process.env.SJEL_DATA_DIR || (dev ? '.data' : NODE_DATA_DIR);
	if (dev) mkdirSync(dataDir, { recursive: true });
	// Creating it could write personal data beside an encrypted volume that is not mounted.
	if (!existsSync(dataDir)) throw new Error(`The data folder ${dataDir} does not exist.`);
	for (const folder of ['snapshots', 'media']) mkdirSync(join(dataDir, folder), { recursive: true });

	const db = openDatabase(join(dataDir, 'sjel.sqlite'));
	const applied = migrate(db, AREAS, () =>
		backupDatabase(db, backupPath(dataDir, 'before-migration'))
	);
	if (applied.length) console.log(`Migrated: ${applied.join(', ')}`);
	const allowed = {
		admins: parseNames(process.env.SJEL_ADMINS),
		devices: parseNames(process.env.SJEL_DEVICES)
	};
	if (!allowed.admins.size) console.warn('SJEL_ADMINS is empty, so every login is refused.');
	if (!dev && !allowed.devices.size)
		console.warn('SJEL_DEVICES is empty, so every device is refused.');
	const mapsDir = process.env.SJEL_MAPS_DIR || (dev ? join(dataDir, 'maps') : NODE_MAPS_DIR);
	app = { dataDir, mapsDir, allowed, db, snapshots: new SnapshotStore(join(dataDir, 'snapshots')) };
	process.once('sveltekit:shutdown' as never, () => db.close());
}

export function getApp(): App {
	if (!app) throw new Error('The app has not started.');
	return app;
}
