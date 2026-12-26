/**
 * Makes a new data folder from the `trips.json` of `GET /api/trips/export`, for a check or after a loss. Prints totals only.
 *
 *   bun test/rebuild-trips.ts <trips.json> <new data folder> && bun test/serve.ts <data folder>
 */
import { existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { migrate, openDatabase } from '../src/lib/server/database.js';
import { records } from '../src/lib/server/records/migrations.js';
import { exportTotals, exportTrips, rebuildTrips, type TripsExport } from '../src/lib/server/trips/export.js';
import { trips } from '../src/lib/server/trips/migrations.js';

const [source, folder] = process.argv.slice(2);
if (!source || !folder) throw new Error('Usage: bun test/rebuild-trips.ts <trips.json> <new data folder>');
const file = join(folder, 'sjel.sqlite');
if (existsSync(file)) throw new Error('This folder has a database already.');
const all = (await Bun.file(source).json()) as TripsExport;
mkdirSync(folder, { recursive: true, mode: 0o700 });
const db = openDatabase(file);
migrate(db, [records, trips]);
rebuildTrips(db, all);
const again = exportTrips(db);
const same = JSON.stringify({ ...again, exported: all.exported }) === JSON.stringify(all);
db.close();
console.log(JSON.stringify(exportTotals(again)));
console.log(same ? 'The rebuilt trips are the same as the export.' : 'The rebuilt trips differ from the export.');
process.exit(same ? 0 : 1);
