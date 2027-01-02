/** Builds the app and checks the production server on a real Unix socket. */
import { Database } from 'bun:sqlite';
import { afterAll, beforeAll, expect, test } from 'bun:test';
import { cpSync, mkdirSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { localTime } from '../src/lib/trips/time.js';
import { bundle, decisions, scan, stack, stars } from './fixtures.js';

const web = join(import.meta.dir, '..');
// A socket path has at most 104 characters on macOS, which the usual temporary folder can exceed.
const folder = mkdtempSync('/tmp/sjel-web-');
const socket = join(folder, 'app.sock');
const release = join(folder, 'release');
const data = join(folder, 'data');
const maps = join(folder, 'maps');
const railSocket = join(folder, 'rail.sock');
const DEVICE = { 'X-Forwarded-For': '100.64.0.1' };
const ME = { ...DEVICE, 'Tailscale-User-Login': 'me@example.com' };
const WRITE = { ...ME, 'X-Sjel': '1', 'Content-Type': 'application/json' };

const TRIP_WRITES = ['/api/trips', '/api/trips/owner', '/api/trips/t/changes', '/api/trips/t/restore', '/api/trips/t/packing', '/api/trips/t/undelete', '/api/trips/points'];

let server: Bun.Subprocess;

function start(settings: Record<string, string>) {
	return Bun.spawn([process.execPath, join(release, 'index.js')], {
		cwd: folder,
		env: { PATH: process.env.PATH, ...settings },
		stdout: 'pipe',
		stderr: 'pipe'
	});
}
const get = (path: string, init: RequestInit = {}) =>
	fetch(`http://sjel${path}`, { ...init, unix: socket });
const send = (method: string, path: string, body: unknown, headers: Record<string, string> = WRITE) =>
	get(path, { method, headers, body: typeof body === 'string' ? body : JSON.stringify(body) });

const AREA_WRITES = [
	['POST', '/api/life/week'],
	['POST', '/api/finance/scenarios'], ['PATCH', '/api/finance/scenarios'],
	['PUT', '/api/finance/ideas'], ['POST', '/api/finance/ideas'],
	['PUT', '/api/finance/draft'], ['DELETE', '/api/finance/draft'],
	['POST', '/api/explore'], ['POST', '/api/records/people/explore'],
	['PATCH', '/api/records/items/item-1'],
	['DELETE', '/api/records/people/person-1'],
	['POST', '/api/records/people'],
	['POST', '/api/records/reading'],
	['POST', '/api/reading/metadata'],
	['PUT', '/api/reading/metadata'],
	['POST', '/api/records/people/owner'],
	['PATCH', '/api/records/items'],
	['POST', '/api/records/undo'],
	['POST', '/api/actions/create'],
	['POST', '/api/records/people/actions/change'],
	['PUT', '/api/gear/pictures/item-1'],
	['PUT', '/api/rooms/scans'],
	['PUT', '/api/rooms/splats/any/2026-01-31'],
	['PUT', '/api/rooms/fronts/any/2026-01-31'],
	['PUT', '/api/settings/map'],
	['POST', '/api/projects/text'],
	['POST', '/api/projects/next/settle'],
	['POST', '/api/rooms/layouts'],
	['PUT', '/api/rooms/layouts/any'],
	['DELETE', '/api/rooms/layouts/any']
] as const;

beforeAll(async () => {
	const build = Bun.spawnSync([process.execPath, '--bun', 'run', 'build'], { cwd: web });
	if (!build.success) throw new Error(`${build.stdout}\n${build.stderr}`);
	// Outside the repository, so a missing dependency cannot come from node_modules.
	cpSync(join(web, 'build'), release, { recursive: true });
	mkdirSync(data);
	mkdirSync(maps);
	writeFileSync(join(maps, 'world.pmtiles'), '0123456789'.repeat(1000));
	server = start({
		SOCKET_PATH: socket,
		SJEL_DATA_DIR: data,
		SJEL_MAPS_DIR: maps,
		SJEL_ADMINS: 'me@example.com',
		SJEL_DEVICES: '100.64.0.1',
		SJEL_RAIL_SOCKET: railSocket,
		SJEL_STATUS_DIR: folder,
		SJEL_DEV_LOGIN: 'me@example.com',
		NODE_ENV: 'development'
	});
	for (let i = 0; i < 100; i++) {
		if (await get('/healthz').then((r) => r.ok, () => false)) return;
		await Bun.sleep(50);
	}
	throw new Error('The server did not start.');
}, 60_000);

afterAll(async () => {
	server?.kill();
	await server?.exited;
	rmSync(folder, { recursive: true });
});

test('health answers with the commit and without a login', async () => {
	const head = Bun.spawnSync(['git', 'rev-parse', 'HEAD'], { cwd: web }).stdout.toString().trim();
	const response = await get('/healthz');
	expect(response.status).toBe(200);
	const { status, commit } = (await response.json()) as { status: string; commit: string };
	expect([status, commit.replace(/-dirty$/, '')]).toEqual(['ok', head]);
});

test('the build does not know the development login', async () => {
	const files = [...new Bun.Glob('**/*.js').scanSync(release)];
	expect(files.length).toBeGreaterThan(10);
	for (const file of files)
		expect(await Bun.file(join(release, file)).text()).not.toContain('SJEL_DEV_LOGIN');
});

test('pages and writes refuse a missing or unknown login or device', async () => {
	const strangers: Record<string, string>[] = [
		{ ...DEVICE },
		{ ...DEVICE, 'Tailscale-User-Login': 'other@example.com' },
		{ 'Tailscale-User-Login': 'me@example.com' },
		{ ...ME, 'X-Forwarded-For': '100.64.0.2' }
	];
	const { 'Tailscale-User-Login': _, 'X-Forwarded-For': __, ...write } = WRITE;
	for (const login of strangers) {
		expect((await get('/api/finance/scenarios', { headers: login })).status).toBe(403);
		expect((await get('/api/finance/draft', { headers: login })).status).toBe(403);
		expect((await get('/api/finance/ideas', { headers: login })).status).toBe(403);
		expect((await get('/api/life/week', { headers: login })).status).toBe(403);
		expect((await get('/api/records/reading', { headers: login })).status).toBe(403);
		expect((await get('/api/reading/metadata', { headers: login })).status).toBe(403);
		expect((await get('/reading', { headers: login })).status).toBe(403);
		for (const path of ['/', '/explore', '/explore/map', '/api/maps/world.pmtiles', '/api/explore', '/api/records/people/explore', '/api/model', '/security', '/projects', '/api/queue', '/calendar', '/calendar/hours', '/api/calendar', '/api/calendar/hours', '/api/search', '/api/today', '/tools', '/nothing', '/__data.json', '/trips', '/trips/t', '/trips/offline', '/api/trips', '/api/trips/bookings', '/api/trips/parts', '/api/trips/export', '/api/trips/owner', '/api/trips/t', '/api/trips/offline', '/life/offline', '/api/life/offline', '/api/trips/places?q=a', '/api/trips/gear', '/map', '/gear', '/gear/item-1', '/gear/item-1/picture', '/rooms', '/rooms/a/b', '/rooms/a/b/splat', '/api/rooms/splats', '/api/rooms/scans', '/api/rooms/scans/a/b', '/journeys', '/trips/compare', '/trips/t/map', '/settings'])
			expect((await get(path, { headers: login })).status).toBe(403);
		const headers = { ...write, ...login };
		expect((await send('PUT', '/api/snapshots/stack', stack, headers)).status).toBe(403);
		expect((await send('POST', '/api/import', bundle(), headers)).status).toBe(403);
		for (const path of TRIP_WRITES) expect((await send('POST', path, {}, headers)).status).toBe(403);
		for (const [method, path] of AREA_WRITES)
			expect((await send(method, path, {}, headers)).status).toBe(403);
		for (const path of ['/api/journeys', '/api/journeys/stations', '/api/decisions/answers', '/api/decisions/answers/settle'])
			expect((await send('POST', path, {}, headers)).status).toBe(403);
	}
	expect(readdirSync(join(data, 'snapshots'))).toEqual([]);
});

test('a base map answers with exactly the asked part, also over the socket', async () => {
	const part = await get('/api/maps/world.pmtiles', { headers: { ...ME, Range: 'bytes=5003-5007', 'Accept-Encoding': 'gzip, br' } });
	expect([part.status, part.headers.get('Content-Range'), part.headers.get('Content-Length'), part.headers.get('Content-Encoding')]).toEqual([206, 'bytes 5003-5007/10000', '5', null]);
	expect(await part.text()).toBe('34567');
	expect((await get('/api/maps/world.pmtiles?v=x', { headers: ME })).headers.get('Cache-Control')).toBe('private, max-age=31536000, immutable');
	expect((await get('/api/maps/none.pmtiles', { headers: ME })).status).toBe(404);
	expect(await (await get('/explore/map', { headers: ME })).text()).toContain('/api/maps/world.pmtiles?v=');
	const old = await get('/explore?view=map&at=place:x', { headers: ME, redirect: 'manual' });
	expect([old.status, old.headers.get('Location')]).toEqual([307, '/explore/map?at=place:x']);
});

test('an installed app from before the queue was removed reads an empty one', async () => {
	const answer = (await (await get('/api/queue', { headers: ME })).json()) as { checkedAt: number; queue: { expiresAt: number } };
	expect(answer).toMatchObject({ queue: { nodes: [], jobs: [] } });
	expect(answer.queue.expiresAt).toBeGreaterThan(answer.checkedAt);
	for (const method of ['POST', 'PUT', 'PATCH', 'DELETE'])
		expect((await send(method, '/api/queue', {})).status).toBe(405);
});

test('Home takes the figures of the machine from the node status, and shows none without them', async () => {
	const home = async () => (await get('/', { headers: ME })).text();
	const services = [{ name: 'sjel-web', state: 'active' }];
	const write = (more: object) => Bun.write(join(folder, 'status.json'), JSON.stringify({ schema: 1, generated: Math.floor(Date.now() / 1000), services, failed_units: [], ...more }));
	const figures = { node: 'node-a', cpu: { temp_c: 48, load1: 1.44 }, memory: { used_mb: 4096, total_mb: 16384 } };
	await write(figures);
	const full = await home();
	for (const text of ['node-a', '48 °C', 'Load 1.4', '4.0 of 16.0 GB memory', '1 service active']) expect(full).toContain(text);
	expect(full).not.toContain('Queue');
	await write({});
	const bare = await home();
	expect(bare).toContain('1 service active');
	expect(bare).not.toContain('°C');
	await write({ ...figures, generated: Math.floor(Date.now() / 1000) - 3600 });
	const old = await home();
	expect(old).toContain('Service status out of date');
	expect(old).not.toContain('48 °C');
	rmSync(join(folder, 'status.json'));
});

test('a write needs its header, a known name, JSON and a valid size', async () => {
	const { 'X-Sjel': _, ...noHeader } = WRITE;
	expect((await send('PUT', '/api/snapshots/stack', stack, noHeader)).status).toBe(403);
	expect((await send('POST', '/api/import', bundle(), noHeader)).status).toBe(403);
	for (const path of TRIP_WRITES) expect((await send('POST', path, {}, noHeader)).status).toBe(403);
	for (const [method, path] of AREA_WRITES)
		expect((await send(method, path, {}, noHeader)).status).toBe(403);
	expect((await send('PUT', '/api/snapshots/other', {})).status).toBe(404);
	expect((await send('PUT', '/api/snapshots/stack', '{')).status).toBe(400);
	expect((await send('PUT', '/api/snapshots/stack', {})).status).toBe(422);
	expect(
		(await send('PUT', '/api/snapshots/stack', '{}', { ...WRITE, 'Content-Type': 'text/csv' })).status
	).toBe(415);
	const large = JSON.stringify({ ...stack, more: 'x'.repeat(4 * 1024 * 1024) });
	expect((await send('PUT', '/api/snapshots/stack', large)).status).toBe(413);
	expect(readdirSync(join(data, 'snapshots'))).toEqual([]);
});

test('the pages say that data is missing, and then show it', async () => {
	const empty = await (await get('/', { headers: ME })).text();
	expect(empty).toContain('Not everything is known');
	expect(empty).toMatch(/Security<\/a>, no data yet/);
	expect(await (await get('/map', { headers: ME })).text()).toContain('No data yet.');
	expect((await send('PUT', '/api/snapshots/decisions', decisions)).status).toBe(200);
	expect((await send('PUT', '/api/snapshots/stack', stack)).status).toBe(200);
	expect((await send('PUT', '/api/snapshots/stars', stars)).status).toBe(200);
	const tasks = { schema_version: 1, generated: new Date().toISOString(), tasks: [{ path: 'Projects/Demo/Tasks/Check map.md', due: null, priority: 1, doing: true }] };
	expect((await send('PUT', '/api/snapshots/tasks', tasks)).status).toBe(200);
	const pages: [string, string][] = [
		['/', 'Check map'],
		['/', 'obsidian://open?'],
		['/', '2 things need you'],
		['/security', 'This data is old.'],
		['/projects', 'Hourly snapshots'],
		['/projects', 'own/auto'],
		['/projects?q=watched&filter=updates', '1 of 2 projects'],
		['/projects?q=nothing', 'No project matches.'],
		['/projects/own/auto', 'Alpha/UI'],
		['/tools', 'User interfaces'],
		['/tools/technology/Alpha%2FUI', 'GHSA-alpha'],
		['/tools/repositories?q=beta', 'example/beta'],
		['/tools/packages?kind=brew', 'delta'],
		['/tools/packages/npm:alpha', 'It is small'],
		['/map', 'My projects'],
		['/map?at=technology:Alpha/UI', 'Used in'],
		['/map?at=project:gone', 'The data no longer has this entry.']
	];
	for (const [path, text] of pages) {
		const response = await get(path, { headers: ME });
		expect([path, response.status]).toEqual([path, 200]);
		expect(await response.text()).toContain(text);
	}
	expect((await get('/tools/technology/Unknown', { headers: ME })).status).toBe(404);
});

test('Projects shows what happens now, and a session title only on the page of its repository', async () => {
	const page = async (path: string) => (await get(path, { headers: ME })).text();
	expect(await page('/projects')).toContain('No live activity yet.');
	const commit = { id: 'aaaaaaa', subject: 'Hang the invented door', at: Date.now() };
	const activity = {
		schema_version: 1, generated: new Date().toISOString(), problems: [], jobs: [], nodes: [],
		repos: [{ path: 'own/shed', branch: 'main', commit, changed: 0, ahead: 0, agents: [{ agent: 'claude', title: 'An invented title', turn: 'agent', live: true, at: Date.now() }], checks: { state: 'failed', commit: 'aaaaaaa', at: Date.now(), url: null }, release: null },
			{ path: 'clients/bakery', branch: 'main', commit, changed: 0, ahead: 0, agents: [{ agent: 'pi', title: 'A title for the client', turn: 'agent', live: true, at: Date.now() }], checks: null, release: null }]
	};
	expect((await send('PUT', '/api/snapshots/activity', activity)).status).toBe(200);
	const list = await page('/projects');
	for (const text of ['id="now"', 'Claude is working', 'checks failed', 'href="/projects/own/shed"']) expect(list).toContain(text);
	expect(list).not.toContain('An invented title');
	expect(list).not.toContain('No live activity yet.');
	const shed = await page('/projects/own/shed');
	for (const text of ['An invented title', 'Hang the invented door', 'Checks failed']) expect(shed).toContain(text);
	const client = await page('/projects/client/bakery');
	expect(client).toContain('Pi is working');
	expect(client).not.toContain('A title for the client');
	expect((await send('PUT', '/api/snapshots/activity', { ...activity, generated: new Date(Date.now() - 3600_000).toISOString() })).status).toBe(200);
	const old = await page('/projects');
	expect(old).toContain('Live activity from the Mac: 1 hour ago.');
	expect(old).not.toContain('id="now"');
	expect((await get('/projects/own/nothing', { headers: ME })).status).toBe(404);
});

test('a journey search reaches the search service only with its header and a small body', async () => {
	const wanted = { from: 'Köln Hbf', to: 'München Hbf', arrive_by: '2027-01-12T15:00' };
	const page = async () => (await get('/journeys', { headers: ME })).text();
	const links = async (path: string) =>
		(await (await get(path, { headers: ME })).text()).split('href="/journeys"').length - 1;
	expect(await page()).toContain('Search is not available');
	// Only the manual entry on Trips stays. The sidebar must not offer a search that cannot run.
	expect([await links('/'), await links('/trips')]).toEqual([0, 1]);
	expect(await (await get('/trips', { headers: ME })).text()).toContain('Add a train');
	expect(await page()).toContain('Add a train by hand');
	expect((await send('POST', '/api/journeys', wanted)).status).toBe(503);
	expect((await get('/', { headers: ME })).status).toBe(200);

	const seen: unknown[] = [];
	const answer = await Bun.file(join(web, '../rail/fixtures/search-answer.json')).json();
	const rail = Bun.serve({
		unix: railSocket,
		async fetch(request) {
			if (request.method === 'GET') return Response.json({ status: 'ok' });
			seen.push([new URL(request.url).pathname, await request.json()]);
			return Response.json(answer);
		}
	});
	try {
		expect(await page()).not.toContain('Search is not available');
		// One in the sidebar, and one in the menu of Trips.
		expect([await links('/'), await links('/trips')]).toEqual([1, 2]);
		const { 'X-Sjel': _, ...noHeader } = WRITE;
		expect((await send('POST', '/api/journeys', wanted, noHeader)).status).toBe(403);
		expect((await send('POST', '/api/journeys', { ...wanted, from: 'x'.repeat(5000) })).status).toBe(413);
		expect((await send('POST', '/api/journeys', '{')).status).toBe(400);
		expect((await get('/api/journeys', { headers: ME })).status).toBe(405);
		expect(seen).toEqual([]);
		const response = await send('POST', '/api/journeys', wanted);
		expect(response.status).toBe(200);
		expect(await response.json()).toMatchObject({ recommended: { dep: { clock: '07:55' }, price: null } });
		expect(seen).toEqual([['/v1/search', wanted]]);
	} finally {
		await rail.stop(true);
	}
});

test('the build keeps light-dark(), so a pane on a picture has light text also in light mode', async () => {
	const styles = [...new Bun.Glob('client/_app/immutable/assets/*.css').scanSync(release)];
	const all = (await Promise.all(styles.map((path) => Bun.file(join(release, path)).text()))).join('');
	expect(all).toContain('--text:light-dark(');
	expect(all).not.toContain('--lightningcss-');
});

test('a page inside the Swift apps has no menu', async () => {
	const menu = 'aria-label="Areas"';
	const page = async (agent: string) => (await get('/life', { headers: { ...ME, 'User-Agent': agent } })).text();
	expect(await page('Mozilla/5.0 (iPhone) AppleWebKit/605.1.15')).toContain(menu);
	const screen = await page('Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 SjelScreen/1');
	expect(screen).not.toContain(menu);
	expect(screen).toContain('id="content"');
});

test('a page has a strict content security policy and is not stored', async () => {
	const { headers } = await get('/', { headers: ME });
	const policy = headers.get('content-security-policy')!;
	expect(policy).toContain("default-src 'none'");
	expect(policy).toContain("frame-ancestors 'none'");
	expect(policy).not.toContain('unsafe');
	expect(headers.get('cache-control')).toBe('private, no-store');
	expect(headers.get('x-content-type-options')).toBe('nosniff');
});

test('an import answers with counts and is idempotent', async () => {
	type Answer = { counts: Record<string, { added: number; unchanged: number }> };
	const first = (await (await send('POST', '/api/import', bundle())).json()) as Answer;
	expect(first.counts.items).toMatchObject({ added: 2, unchanged: 0 });
	const second = (await (await send('POST', '/api/import', bundle())).json()) as Answer;
	expect(second.counts.items).toMatchObject({ added: 0, unchanged: 2 });
	expect((await send('POST', '/api/import', { schema_version: 1 })).status).toBe(422);
});

test('a vault trip is read-only until the move, and a trip that was made here is not', async () => {
	const sample = await Bun.file(join(web, '../records-export/sample.json')).json();
	expect((await send('POST', '/api/import', sample)).status).toBe(200);
	const trip = sample.trips[0] as { id: string };
	const fresh = { title: 'Test week', start: '2031-03-01', end: '2031-03-03', timezone: 'Europe/Berlin', currency: 'EUR' };
	const change = { base_revision: 0, summary: 'Title', operations: [{ type: 'update_trip', changes: { title: 'New title' } }] };
	const path = `/api/trips/${trip.id}`;

	const page = await get(`/trips/${trip.id}`, { headers: ME });
	expect(page.status).toBe(200);
	expect(await page.text()).toContain('This trip lives in the vault');
	expect((await send('POST', `${path}/changes`, change)).status).toBe(409);

	const samples = (await Bun.file(join(web, 'samples/trips-2027.json')).json()) as { id: string; title: string }[];
	for (const body of samples) {
		expect((await send('POST', '/api/trips', body)).status).toBe(200);
		expect((await send('POST', '/api/trips', body)).status).toBe(409);
		const text = await (await get(`/trips/${body.id}`, { headers: ME })).text();
		expect(text).toContain('A sample from public sources');
	}
	const { trips } = (await (await get('/api/trips', { headers: ME })).json()) as { trips: object[] };
	expect(trips).toContainEqual({ id: samples[0]!.id, title: samples[0]!.title, editable: true });
	expect(trips).toContainEqual({ id: trip.id, title: sample.trips[0].fields.title ?? sample.trips[0].name, editable: false });
	expect(await (await get('/trips/compare', { headers: ME })).text()).toContain('Open questions');
	const own = `/api/trips/${samples[0]!.id}`;
	const { 'X-Sjel': _, ...noHeader } = WRITE;
	expect((await send('DELETE', own, {}, noHeader)).status).toBe(403);
	expect((await send('DELETE', path, {})).status).toBe(409);
	expect((await send('DELETE', own, {})).status).toBe(200);
	expect((await get(`/trips/${samples[0]!.id}`, { headers: ME })).status).toBe(404);
	expect(await (await get(`/trips?deleted=${samples[0]!.id}`, { headers: ME })).text()).toContain('Deleted “China”');
	expect((await send('POST', `${own}/undelete`, {})).status).toBe(200);
	const clash = structuredClone(sample);
	clash.trips[0].id = samples[0]!.id;
	expect((await send('POST', '/api/import', clash)).status).toBe(409);

	const move = async (body: object) => (await (await send('POST', '/api/trips/owner', body)).json()) as Record<string, unknown>;
	expect((await send('POST', '/api/trips/owner', { owner: 'app', write: true })).status).toBe(422);
	// The trip of the import before is not in this bundle.
	const body = { owner: 'app', bundle: sample, accept_missing: 1 };
	expect(await move(body)).toMatchObject({ owner: 'vault', written: false, problem: null });
	expect((await send('POST', `${path}/changes`, change)).status).toBe(409);
	const moved = await move({ ...body, write: true });
	expect(moved).toMatchObject({ owner: 'app', written: true });
	const copy = new Database(join(data, 'backups', moved.backup as string), { readonly: true });
	expect(copy.query("select owner from record_owners where kind = 'trips'").get()).toEqual({ owner: 'vault' });
	copy.close();
	expect(await (await get('/api/trips/owner', { headers: ME })).json()).toMatchObject({ owner: 'app' });
	const copied = (await (await get('/api/trips/export', { headers: ME })).json()) as { totals: object; files: { name: string }[] };
	expect(copied.totals).toMatchObject({ trips: 2 + samples.length, from_vault: 2 });
	expect(copied.files.length).toBe(3 + samples.length);
	expect(((await (await send('POST', `${path}/changes`, change)).json()) as { revision: number }).revision).toBe(1);
	// The same base again is stale.
	expect((await send('POST', `${path}/changes`, change)).status).toBe(409);
	const { id } = (await (await send('POST', '/api/trips', fresh)).json()) as { id: string };
	const booking = { type: 'add_booking', date: '2031-03-02', item: { id: 'ferry', kind: 'transport', title: 'Ferry', time: '09:05', currency: 'EUR', state: 'confirmed' }, source: { id: 'mail', title: 'Mail', url: 'https://mail.example/t4', notes: '' } };
	const add = (base_revision: number) => send('POST', `/api/trips/${id}/changes`, { base_revision, summary: 'Add Ferry', operations: [booking] });
	expect([(await add(1)).status, (await add(1)).status, (await add(2)).status]).toEqual([200, 409, 422]);
	const { trips: open } = (await (await get('/api/trips/bookings', { headers: ME })).json()) as { trips: { id: string }[] };
	expect(open.find((t) => t.id === id)).toEqual({ id, title: 'Test week', start: '2031-03-01', end: '2031-03-03', timezone: 'Europe/Berlin', currency: 'EUR', revision: 2, booked: [{ url: 'https://mail.example/t4', item_id: 'ferry' }] } as never);
	expect((await get(`/trips/${id}`, { headers: ME })).status).toBe(200);
	expect((await get('/trips/unknown', { headers: ME })).status).toBe(404);
	expect((await send('POST', `${path}/changes`, { base_revision: 1 })).status).toBe(422);

	// After a rollback, Home and the list still open with a trip that a newer release saved.
	const now = localTime(Date.now(), fresh.timezone).date;
	const running = (await (await send('POST', '/api/trips', { ...fresh, title: 'Newer week', start: now, end: now })).json()) as { id: string };
	expect(await (await get('/', { headers: ME })).text()).toContain('Newer week');
	const newer = new Database(join(data, 'sjel.sqlite'));
	newer.query("update trip_plans set plan = json_set(plan, '$.format', 2) where trip_id = ?").run(running.id);
	newer.close();
	const home = await get('/', { headers: ME });
	const homeText = await home.text();
	expect([home.status, homeText.includes('Newer week')]).toEqual([200, false]);
	expect(homeText).toContain('one needs a newer version of the app');
	const broken = new Database(join(data, 'sjel.sqlite'));
	const plan = broken.query<{ plan: string }, [string]>('select plan from trip_plans where trip_id = ?').get(running.id)!.plan;
	const setPlan = broken.query('update trip_plans set plan = ? where trip_id = ?');
	setPlan.run('{"format": 1, "days": null}', running.id);
	const unreadable = await get('/', { headers: ME });
	expect([unreadable.status, await unreadable.text()]).toEqual([200, expect.stringMatching(/Trips<\/a>, not readable/)]);
	setPlan.run(plan, running.id);
	broken.close();
	expect(await (await get('/trips', { headers: ME })).text()).toContain('Needs a newer version of the app');
	expect((await get('/trips/compare', { headers: ME })).status).toBe(200);
	expect((await get('/api/trips/offline', { headers: ME })).status).toBe(200);
});

test('the service worker is a public file, and the answer that it stores is not', async () => {
	const worker = await get('/service-worker.js');
	expect(worker.status).toBe(200);
	const script = await worker.text();
	expect(script).toContain('/api/trips/offline');
	expect(script).not.toContain('Test week');
	const copy = await get('/api/trips/offline', { headers: ME });
	expect(copy.headers.get('cache-control')).toBe('private, no-store');
	const body = (await copy.json()) as { schema: number };
	expect(Object.keys(body)).toEqual(['schema', 'saved_at', 'trip']);
	expect(body.schema).toBe(1);
	expect(await (await get('/trips/offline', { headers: ME })).text()).not.toContain('Test week');
	expect(script).toContain('/api/life/offline');
	const life = await get('/api/life/offline', { headers: ME });
	expect(life.headers.get('cache-control')).toBe('private, no-store');
	expect(Object.keys((await life.json()) as object)).toEqual(['schema', 'saved_at', 'goals']);
	expect((await get('/life/offline', { headers: ME })).status).toBe(200);
});

test('the search finds names in every area but never a person, and offers only what this app may change', async () => {
	const answer = (await (await get('/api/search', { headers: ME })).json()) as { schema: number; saved_at: number; entries: { kind: string; title: string; href: string }[] };
	const { entries } = answer;
	expect([answer.schema, Math.abs(Date.now() - answer.saved_at) < 60_000]).toEqual([1, true]);
	const kinds = new Set(entries.map(({ kind }) => kind));
	expect([...kinds].sort()).toEqual(['action', 'item', 'page', 'place', 'project', 'task', 'trip']);
	expect(entries.some(({ href }) => href.startsWith('/people'))).toBe(false);
	expect(entries.map(({ href }) => href)).not.toContain('/gear#new');
});

test('the copies for the native apps are read-only and need a login', async () => {
	for (const path of ['/api/projects', '/api/map', '/api/tools']) {
		expect((await get(path)).status).toBe(403);
		expect((await send('POST', path, {})).status).toBe(405);
		expect(await (await get(path, { headers: ME })).json()).toMatchObject({ schema: 1 });
	}
	const { schema, projects } = (await (await get('/api/projects', { headers: ME })).json()) as { schema: number; projects: { name: string }[] };
	expect([schema, projects.map(({ name }) => name).includes('own/auto')]).toEqual([1, true]);
});

test('the map screen needs a login and the map knows the verdicts', async () => {
	expect((await get('/api/screens/map')).status).toBe(403);
	const page = await get('/api/screens/map', { headers: ME });
	expect(page.headers.get('Content-Type')).toBe('text/html; charset=utf-8');
	expect(await page.text()).toContain('<meta name="sjel-screen" content="1">');
	const { nodes } = (await (await get('/api/map', { headers: ME })).json()) as { nodes: { kind: string; verdict?: string }[] };
	expect(nodes.some(({ kind, verdict }) => kind === 'technology' && verdict)).toBe(true);
	expect(nodes.every(({ kind, verdict }) => kind === 'technology' || verdict === undefined)).toBe(true);
	for (const path of ['/api/map', '/api/explore', '/api/today']) {
		const first = await get(path, { headers: ME });
		const etag = first.headers.get('etag');
		expect([first.status, Boolean(etag)]).toEqual([200, true]);
		const second = await get(path, { headers: { ...ME, 'If-None-Match': etag! } });
		expect(second.status).toBe(304);
	}
});

test('gear is read-only while the vault owns it, and then takes a change with the right revision', async () => {
	const text = async (path: string) => (await get(path, { headers: ME })).text();
	const database = new Database(join(data, 'sjel.sqlite'));
	const revision = () =>
		database.query<{ hash: string }, []>("select hash from items where id = 'item-1'").get()!.hash;
	const patch = (from: string) =>
		send('PATCH', '/api/records/items/item-1', { revision: from, values: { brand: 'Lumo' } });
	const before = revision();
	for (const path of ['/gear?state=all', '/gear/wishlist', '/gear/packing', '/gear/item-1'])
		expect(await text(path)).toContain('Read-only, because the vault still owns the items.');
	expect((await patch(before)).status).toBe(409);
	expect(revision()).toBe(before);

	database.query("update record_owners set owner = 'app' where kind = 'items'").run();
	expect(await text('/gear/item-1')).not.toContain('Read-only');
	const { batch } = (await (await patch(before)).json()) as { batch: string };
	expect(await text('/gear/item-1')).toContain('Lumo');
	expect((await patch(before)).status).toBe(409);
	expect((await send('POST', '/api/records/undo', { batch })).status).toBe(200);
	expect(revision()).toBe(before);
	expect((await send('PATCH', '/api/records/items', { edits: [] })).status).toBe(422);
	const several = (from: string, id = 'item-1') => ({ id, revision: from, values: { location: 'Attic' } });
	expect((await send('PATCH', '/api/records/items', { edits: [several(before), several(before, 'missing')] })).status).toBe(404);
	expect(revision()).toBe(before);
	const moved = await send('PATCH', '/api/records/items', { edits: [several(before)] });
	expect(await moved.clone().json()).toMatchObject({ changed: 1 });
	expect((await send('POST', '/api/records/undo', { batch: ((await moved.json()) as { batch: string }).batch })).status).toBe(200);
	expect(revision()).toBe(before);
	expect((await get('/gear/unknown', { headers: ME })).status).toBe(404);

	const png = Buffer.from('89504e470d0a1a0a00000000', 'hex');
	const put = (body: Uint8Array<ArrayBuffer>) =>
		get('/api/gear/pictures/item-1', { method: 'PUT', headers: { ...WRITE, 'Content-Type': 'image/png' }, body });
	expect((await put(new TextEncoder().encode('<svg></svg>'))).status).toBe(422);
	expect((await get('/gear/item-1/picture', { headers: ME })).status).toBe(404);
	expect((await put(png)).status).toBe(200);
	const gearPic = await get('/gear/item-1/picture', { headers: ME });
	expect([gearPic.headers.get('content-type'), gearPic.headers.get('cache-control')]).toEqual(['image/png', 'private, no-cache']);
	const picTag = gearPic.headers.get('etag');
	expect(Boolean(picTag)).toBe(true);
	expect((await get('/gear/item-1/picture', { headers: { ...ME, 'If-None-Match': picTag! } })).status).toBe(304);
	database.query("update record_owners set owner = 'vault' where kind = 'items'").run();
	database.close();
});

test('a picture goes to a pin and into the export', async () => {
	// A JPEG of 8 by 6 pixels without real content: start, frame, scan, end.
	const jpeg = Buffer.from('ffd8ffc0000b080006000801011100ffda000401007fffd9', 'hex');
	const put = (method: string, path: string, body: Uint8Array<ArrayBuffer>, headers: Record<string, string> = WRITE) =>
		get(path, { method, headers: { ...headers, 'Content-Type': 'image/jpeg' }, body });
	expect((await put('POST', '/api/life/pictures', jpeg, ME)).status).toBe(403);
	expect((await put('POST', '/api/life/pictures', new TextEncoder().encode('<svg></svg>'))).status).toBe(422);
	const { id: picture } = (await (await put('POST', '/api/life/pictures', jpeg)).json()) as { id: string };
	expect((await put('PUT', `/api/life/pictures/${picture}`, jpeg)).status).toBe(200);
	expect((await get(`/api/life/pictures/${picture}`)).status).toBe(403);
	const stored = await get(`/api/life/pictures/${picture}?size=small`, { headers: ME });
	expect(stored.headers.get('content-type')).toBe('image/jpeg');
	expect(Buffer.from(await stored.arrayBuffer()).equals(jpeg)).toBe(true);
	expect((await get(`/api/life/pictures/${'0'.repeat(64)}`, { headers: ME })).status).toBe(404);

	const id = crypto.randomUUID();
	const made = await send('POST', '/api/records/pins', { id, name: 'Pier', values: { picture, x: '-10', y: '0' } });
	expect(made.status).toBe(200);
	const life = (await (await get('/api/life/export', { headers: ME })).json()) as { pictures: string[]; canvas: { nodes: { file: string }[] } };
	expect(life.pictures).toEqual([picture]);
	expect(life.canvas.nodes[0]!.file).toBe(`pictures/${picture}.jpg`);
	const { batch } = (await made.json()) as { batch: string };
	expect((await send('POST', '/api/records/undo', { batch })).status).toBe(200);
});

test('a scan arrives once, and a layout of it needs the right revision', async () => {
	const page = '/rooms/Demo%20flat/2026-01-31_1830';
	const text = async (path: string) => (await get(path, { headers: ME })).text();
	expect(await text('/rooms')).toContain('No scans yet.');
	expect((await send('PUT', '/api/rooms/scans', { ...scan(), stamp: 'never' })).status).toBe(422);
	expect(await text('/rooms')).toContain('No scans yet.');
	expect(await (await send('PUT', '/api/rooms/scans', scan())).json()).toEqual({ stored: true });
	expect(await (await send('PUT', '/api/rooms/scans', scan())).json()).toEqual({ stored: false });
	expect(await text('/rooms')).toContain('31 Jan 2026, 18:30');
	expect(await text(page)).toContain('Demo flat');
	expect(await text('/api/search')).not.toContain('Walk inside the latest scan');
	const content = { moved: [{ id: 'sofa-1', x: 2, y: 1, turn: 0, away: false }], added: [] };
	const made = await send('POST', '/api/rooms/layouts', { flat: 'Demo flat', stamp: '2026-01-31_1830', name: 'Window side', content });
	const { id } = (await made.json()) as { id: string };
	expect(await text(`${page}?layout=${id}`)).toContain('Window side');
	const next = { revision: 1, name: 'Door side', content };
	expect((await send('PUT', `/api/rooms/layouts/${id}`, next)).status).toBe(200);
	expect((await send('PUT', `/api/rooms/layouts/${id}`, next)).status).toBe(409);
	expect((await send('DELETE', `/api/rooms/layouts/${id}`, { revision: 2 })).status).toBe(200);
	expect((await get(`${page}?layout=${id}`, { headers: ME })).status).toBe(404);
	expect((await get('/rooms/Other/2026-01-31', { headers: ME })).status).toBe(404);
});

test('a room gets its photoreal view, and a new training replaces the file', async () => {
	const room = 'Demo%20flat/2026-01-31_1830';
	const files = () => readdirSync(join(data, 'media/rooms'));
	const put = (path: string, body: Uint8Array<ArrayBuffer>) =>
		get(`/api/rooms/splats/${path}`, { method: 'PUT', headers: { ...WRITE, 'Content-Type': 'application/octet-stream' }, body });
	const zip = (text: string) => new Uint8Array([0x50, 0x4b, 3, 4, ...new TextEncoder().encode(text)]);
	const [first, second] = ['a'.repeat(64), 'b'.repeat(64)];
	await send('PUT', '/api/rooms/scans', scan());
	expect((await get(`/rooms/${room}/splat`, { headers: ME })).status).toBe(404);
	expect((await put(`${room}?source=${first}`, new Uint8Array([1, 2, 3, 4]))).status).toBe(422);
	expect((await put(`${room}?source=short`, zip('x'))).status).toBe(422);
	expect((await put(`${room}?source=${first}&start=1,2,x,0,0`, zip('x'))).status).toBe(422);
	expect((await put(`Other/2026-01-31?source=${first}`, zip('x'))).status).toBe(404);
	expect((await put(`${room}?source=${first}&start=1,1.5,2,0.5,-0.1`, zip('one'))).status).toBe(200);
	expect((await (await get('/api/rooms/splats', { headers: ME })).json()).splats[0].start).toBe('1.0000,1.5000,2.0000,0.5000,-0.1000');
	expect((await put(`${room}?source=${second}`, zip('two'))).status).toBe(200);
	expect(files()).toHaveLength(1);
	expect(await (await get('/api/rooms/splats', { headers: ME })).json()).toEqual({ splats: [{ flat: 'Demo flat', stamp: '2026-01-31_1830', source: second, start: '' }] });
	const file = await get(`/rooms/${room}/splat`, { headers: ME });
	expect(file.headers.get('content-type')).toBe('application/octet-stream');
	expect(await file.bytes()).toEqual(zip('two'));
	// The browser keeps a training, but never the file of another one under its address.
	const kept = async (v: string) => (await get(`/rooms/${room}/splat?v=${v}`, { headers: ME })).headers.get('cache-control');
	expect(await kept(second)).toBe('private, max-age=31536000, immutable');
	expect(await kept(first)).toBe('private, no-store');
	expect(file.headers.get('cache-control')).toBe('private, no-store');
	// Only this page may run WebAssembly and start a worker from a blob.
	const policy = async (path: string) => (await get(path, { headers: ME })).headers.get('content-security-policy')!;
	expect(await policy(`/rooms/${room}`)).toMatch(/script-src 'self' 'nonce-[^;]+' 'wasm-unsafe-eval';.*worker-src 'self' blob:$/);
	expect(await policy('/rooms')).not.toContain('blob:');
});

test('Search opens the newest trained scan across flats, even if an older training arrived last', async () => {
	const walks = async () => {
		const { entries } = await (await get('/api/search', { headers: ME })).json();
		return entries.filter((entry: { title: string }) => entry.title === 'Walk inside the latest scan');
	};
	const upload = async (flat: string, stamp: string, trained: boolean) => {
		expect((await send('PUT', '/api/rooms/scans', { ...scan(), flat, stamp })).status).toBe(200);
		if (!trained) return;
		const response = await get(`/api/rooms/splats/${encodeURIComponent(flat)}/${stamp}?source=${'d'.repeat(64)}`, {
			method: 'PUT', headers: { ...WRITE, 'Content-Type': 'application/octet-stream' }, body: new Uint8Array([0x50, 0x4b, 3, 4])
		});
		expect(response.status).toBe(200);
	};
	await upload('New flat', '2027-01-03', false);
	await upload('West #2', '2027-01-02_1845', true);
	await upload('East', '2027-01-02_1800', true);
	expect(await walks()).toMatchObject([{ kind: 'action', detail: 'West #2', href: '/rooms/West%20%232/2027-01-02_1845', more: expect.stringContaining('splat') }]);
});

test('only the map page, and only with a key, has a wider policy', async () => {
	const { id } = (await (await send('POST', '/api/trips', { title: 'Mapped', start: null, end: null, timezone: 'UTC', currency: 'EUR' })).json()) as { id: string };
	const map = `/trips/${id}/map`;
	const without = await get(map, { headers: ME, redirect: 'manual' });
	expect([without.status, without.headers.get('location')]).toEqual([303, `/trips/${id}`]);
	expect(await (await get(`/trips/${id}`, { headers: ME })).text()).not.toContain(`${map}`);

	const other = join(folder, 'map.sock');
	const keyed = start({ SOCKET_PATH: other, SJEL_DATA_DIR: data, SJEL_ADMINS: 'me@example.com', SJEL_DEVICES: '100.64.0.1' });
	const read = (path: string) => fetch(`http://sjel${path}`, { headers: ME, unix: other });
	try {
		for (let i = 0; i < 100 && !(await read('/healthz').then((r) => r.ok, () => false)); i++) await Bun.sleep(50);
		const invented = `invented-${'x'.repeat(30)}`;
		const write = (value: unknown, headers = WRITE) => fetch('http://sjel/api/settings/map', { method: 'PUT', headers, body: JSON.stringify({ value }), unix: other });
		expect((await write(invented, { ...ME, 'Content-Type': 'application/json' } as typeof WRITE)).status).toBe(403);
		expect((await write('invented')).status).toBe(422);
		expect(await (await read('/settings')).text()).toContain('Off.');
		expect((await write(invented)).status).toBe(200);
		const page = await read(map);
		const policy = page.headers.get('content-security-policy')!;
		expect([page.status, page.headers.get('referrer-policy')]).toEqual([200, 'strict-origin-when-cross-origin']);
		expect(policy).toContain("'strict-dynamic'");
		expect(policy).toContain("default-src 'none'");
		expect(policy).not.toContain('unsafe-inline');
		expect(await page.text()).toContain('invented');
		expect(await (await read(`/trips/${id}`)).text()).toContain(map);
		for (const path of ['/', '/trips', `/trips/${id}`, '/trips/compare', '/trips/offline', '/map', '/settings', '/trips/none/map']) {
			const response = await read(path);
			const other = response.headers.get('content-security-policy') ?? '';
			expect([path, other.includes('google'), response.headers.get('referrer-policy')]).toEqual([path, false, 'same-origin']);
			expect([path, (await response.text()).includes('invented')]).toEqual([path, false]);
		}
		expect(await (await read('/api/trips/offline')).text()).not.toContain('invented');
		expect(await (await read('/settings')).text()).toContain('On.');
		expect((await write(null)).status).toBe(200);
		// Following a redirect can lose Bun's Unix socket and try DNS in the offline guest.
		const off = await fetch(`http://sjel${map}`, { headers: ME, unix: other, redirect: 'manual' });
		expect([off.status, off.headers.get('location')]).toEqual([303, `/trips/${id}`]);
		const destination = await read(off.headers.get('location')!);
		expect(destination.status).toBe(200);
		expect(destination.url).toEndWith(`/trips/${id}`);
	} finally {
		keyed.kill();
		await keyed.exited;
	}
	const output = [keyed.stdout, keyed.stderr].map((stream) => new Response(stream as ReadableStream).text());
	expect((await Promise.all(output)).join('')).not.toContain('invented');
});

test('a project edit goes through the production server and the Mac writer before it disappears', async () => {
	const dir = join(folder, 'plans');
	mkdirSync(dir);
	const settings = join(folder, 'folders');
	const file = join(dir, 'Bench.md');
	await Bun.write(settings, `Plans = ${dir}\n`);
	const header = '---\ntype: project\nnext: Sand\n---\n';
	await Bun.write(file, header + 'Oak\n');
	function notes(input?: unknown) {
		const run = Bun.spawnSync([process.execPath, join(web, 'notes.ts'), settings, ...(input ? ['--write'] : [])], {
			stdin: input ? Buffer.from(JSON.stringify(input)) : 'ignore'
		});
		expect(run.success).toBe(true);
		return JSON.parse(run.stdout.toString());
	}
	const waiting = async () => (await get('/api/projects/next', { headers: ME })).json();
	expect((await send('PUT', '/api/snapshots/notes', notes())).status).toBe(200);
	const proposal = { note: 'Plans/Bench', was: 'Oak\n', body: 'Use **oak**.' };
	expect((await send('POST', '/api/projects/text', proposal)).status).toBe(200);
	const done = notes(await waiting());
	expect(await Bun.file(file).text()).toBe(header + proposal.body + '\n');
	expect((await send('PUT', '/api/snapshots/notes', notes())).status).toBe(200);
	expect(await (await send('POST', '/api/projects/next/settle', done)).json()).toEqual({ settled: 1 });
	expect(await waiting()).toEqual({ schema: 1, steps: [] });
	expect((await send('POST', '/api/projects/text', proposal)).status).toBe(409);
});

test('a concurrent share and paste return one Reading ID, and a lost reply can be retried', async () => {
	const path = '/api/records/reading';
	const phone = { id: crypto.randomUUID(), name: 'Ink', values: { url: 'https://github.com/Sample/Ink.git/', reason: 'Edit', source: 'iPhone' } };
	const web = { id: crypto.randomUUID(), name: 'Ink', values: { url: 'https://github.com/sample/ink', reason: 'Compare', source: 'Web' } };
	const save = async (item: typeof phone) => {
		const response = await send('POST', path, item);
		expect(response.status).toBe(200);
		return await response.json() as { batch: string; id: string; revision: string; known: boolean; name: string };
	};
	const [first, second] = (await Promise.all([save(phone), save(web)])).sort((a, b) => Number(a.known) - Number(b.known));
	expect(first).toMatchObject({ name: 'Ink', known: false });
	expect(second).toMatchObject({ name: 'Ink', known: true, id: first!.id });
	expect(await save(phone)).toEqual({ ...second!, batch: '' });
	const read = async () => (await (await get(path, { headers: ME })).json() as { records: { id: string; fields: { captures: { reason: string }[] } }[] }).records;
	const rows = await read();
	expect(rows).toHaveLength(1);
	expect(rows[0]!.fields.captures.map((item) => item.reason).sort()).toEqual(['Compare', 'Edit']);
	expect((await send('PATCH', path + '/' + first!.id, { revision: first!.revision, values: { status: 'kept' } })).status).toBe(409);
	for (const { batch } of [second!, first!]) expect(await (await send('POST', '/api/records/undo', { batch })).json()).toEqual({ undone: 1, kept: 0 });
	expect(await read()).toHaveLength(0);
});

test('other accounts cannot reach the socket or the data', () => {
	for (const path of [socket, join(data, 'sjel.sqlite'), join(data, 'snapshots', 'stack.json')])
		expect(statSync(path).mode & 0o007).toBe(0);
});

test('the app does not start without a socket or without its data folder', async () => {
	const other = join(folder, 'other.sock');
	for (const [settings, message] of [
		[{ SJEL_DATA_DIR: data, PORT: '0' }, 'Set SOCKET_PATH'],
		[{ SOCKET_PATH: other, SJEL_DATA_DIR: join(folder, 'missing') }, 'does not exist']
	] as const) {
		const failed = start(settings);
		expect(await failed.exited).not.toBe(0);
		expect(await new Response(failed.stderr as ReadableStream).text()).toContain(message);
	}
});
