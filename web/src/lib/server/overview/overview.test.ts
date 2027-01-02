import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { projectTasks } from '../../../../tasks.js';
import { byNext, priorities, task, type OpenTask } from './tasks.js';
import { decisions, stack, stars } from '../../../../test/fixtures.js';
import { SnapshotStore } from './snapshots.js';
import { formatAge, parseTime } from '#lib/overview-time.js';
import * as views from './views.js';

let folder: string;
let store: SnapshotStore;
const bytes = (value: unknown) => new TextEncoder().encode(JSON.stringify(value));
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-snapshots-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));

function filled() {
	store.put('decisions', bytes(decisions));
	store.put('stack', bytes(stack));
	store.put('stars', bytes(stars));
	return views.loadAll(store);
}

test('Home only receives open project task metadata and ranks overdue tasks first', () => {
	const project = join(folder, 'Projects', 'Example');
	const tasks = join(project, 'Tasks');
	mkdirSync(tasks, { recursive: true });
	writeFileSync(join(project, 'Example.md'), '---\npriority: 1\n---\n');
	const add = (name: string, fields: string) => writeFileSync(join(tasks, name + '.md'), '---\ntype: task\n' + fields + '\n---\nPrivate body');
	add('Due & soon', 'status: doing\ndue: 2030-01-02');
	add('Missed', 'status: open\npriority: 3\ndue: 2030-01-01');
	add('Finished', 'status: done');
	add('No date', 'status: open\ndue: 2030-01-02T10:00');
	symlinkSync(join(tasks, 'Missed.md'), join(tasks, 'Copy.md'));
	for (const skip of ['Archive', 'Credentials', '.hidden']) {
		mkdirSync(join(tasks, skip));
		add(skip + '/Skip', 'status: doing');
	}
	const data = projectTasks(folder);
	expect(JSON.stringify(data)).not.toContain('Private body');
	expect(data.tasks).toHaveLength(3);
	expect(data.tasks.find((t) => t.path.endsWith('No date.md'))?.due).toBeNull();
	store.put('tasks', bytes(data));
	const loaded = views.loadAll(store).tasks!;
	const rows = priorities(loaded.tasks, Date.parse('2030-01-01T23:30:00Z'));
	expect(rows[0]).toMatchObject({ title: 'Missed', overdue: true });
	expect(rows[1]).toMatchObject({ doing: true, due: 'Today' });
	expect(rows[1]!.href).toContain('Due%20%26%20soon');
	expect(loaded.tasks.find((t) => t.doing)?.priority).toBe(1);
	expect(views.freshness('tasks', { state: 'ok', data: loaded }, Date.parse(data.generated) + 25 * 3600_000).state).toBe('old');
	for (const path of ['../elsewhere.md', 'Projects/X/Tasks/../Outside.md', 'Projects/X/Tasks/Credentials/S.md'])
		expect(() => store.put('tasks', bytes({ ...data, tasks: [{ ...data.tasks[0], path }] }))).toThrow();
	expect(views.loadAll(store).tasks).toEqual(loaded);
});

test('open tasks stand under what is next', () => {
	const open = (title: string, more: Partial<OpenTask> = {}): OpenTask => ({ path: title, title, project: '', folder: null, href: title, priority: 3, due: null, doing: false, repeat: null, record: null, ...more });
	const rows = [open('Rest'), open('Soon', { priority: 2 }), open('In a week', { due: '2030-01-08' }), open('In eight days', { due: '2030-01-09' }), open('Today', { due: '2030-01-01' }), open('Missed', { due: '2029-12-30' }), open('Started', { doing: true }), open('Marked', { priority: 1 })];
	const groups = byNext(rows, Date.parse('2030-01-01T12:00:00Z')).map(({ name, tasks }) => [name, tasks.map(({ title }) => title)]);
	expect(groups).toEqual([['Now', ['Missed', 'Marked', 'Today', 'Started']], ['Next', ['Soon', 'In a week']], ['Later', ['In eight days', 'Rest']]]);
});

test('a project inside another one keeps its own name and priority', () => {
	const inner = join(folder, 'Projects', 'Home', 'Garden');
	mkdirSync(join(inner, 'Tasks'), { recursive: true });
	writeFileSync(join(folder, 'Projects', 'Home', 'Home.md'), '---\npriority: 3\n---\n');
	writeFileSync(join(inner, 'Garden.md'), '---\npriority: 1\n---\n');
	writeFileSync(join(inner, 'Tasks', 'Water.md'), '---\ntype: task\nstatus: open\n---\n');
	const { tasks } = projectTasks(folder);
	expect(tasks).toMatchObject([{ path: 'Projects/Home/Garden/Tasks/Water.md', priority: 1 }]);
	expect(priorities(tasks.map((t) => task(t, '')), 0)[0]).toMatchObject({ project: 'Garden', title: 'Water' });
});

test('a snapshot is stored as it was sent and read again after a change', () => {
	expect(store.get('stack')).toEqual({ state: 'missing' });
	store.put('stack', bytes(stack));
	expect(readFileSync(join(folder, 'stack.json'))).toEqual(Buffer.from(bytes(stack)));
	expect(store.get('stack')).toMatchObject({ state: 'ok', data: { generated: stack.generated } });
	store.put('stack', bytes({ ...stack, generated: '2026-02-01T00:00:00' }));
	expect(store.get('stack')).toMatchObject({ data: { generated: '2026-02-01T00:00:00' } });
});

test('a wrong snapshot is refused and the old file stays', () => {
	store.put('stack', bytes(stack));
	const wrong: [Uint8Array, string][] = [
		[bytes({ ...stack, schema_version: 2 }), 'schema_version is not 1.'],
		[bytes({ ...stack, technologies: [{}] }), 'technologies[0].name is not a text.'],
		[bytes(stack).slice(0, 50), 'The body is not valid JSON.'],
		[bytes(null), 'The document is not an object.']
	];
	for (const [body, message] of wrong) expect(() => store.put('stack', body)).toThrow(message);
	expect(readdirSync(folder)).toEqual(['stack.json']);
	expect(store.get('stack')).toMatchObject({ state: 'ok' });
});

test('a file of another version is unreadable and not an error', () => {
	writeFileSync(join(folder, 'decisions.json'), '{"schema_version": 3}');
	expect(store.get('decisions')).toEqual({ state: 'unreadable' });
	expect(views.loadAll(store).decisions).toBeNull();
});

test('a time without a zone is a time in Berlin', () => {
	expect(parseTime('2026-01-02T12:00:00')).toBe(Date.parse('2026-01-02T11:00:00Z'));
	expect(parseTime('2026-07-02T12:00:00')).toBe(Date.parse('2026-07-02T10:00:00Z'));
	// The clock changes on 2026-03-29 at 02:00.
	expect(parseTime('2026-03-29T01:30:00')).toBe(Date.parse('2026-03-29T00:30:00Z'));
	expect(parseTime('2026-03-29T03:30:00')).toBe(Date.parse('2026-03-29T01:30:00Z'));
	expect(parseTime('2026-01-02T12:00:00+05:00')).toBe(Date.parse('2026-01-02T07:00:00Z'));
	expect(parseTime('soon')).toBeNull();
	expect(formatAge(0, 90 * 60_000)).toBe('1 hour ago');
	expect(formatAge(0, 72 * 3600_000)).toBe('3 days ago');
});

test('old, partial and future data is marked', () => {
	const scan = decisions.scope_times.repos * 1000;
	const state = (data: typeof decisions, now: number) =>
		views.freshness('decisions', { state: 'ok', data }, now).state;
	expect(state(decisions, scan + 47 * 3600_000)).toBe('ok');
	expect(state(decisions, scan + 49 * 3600_000)).toBe('old');
	expect(state(decisions, scan - 2 * 3600_000)).toBe('old');
	const { apps: _, ...partial } = decisions.scope_times;
	expect(state({ ...decisions, scope_times: partial }, scan)).toBe('old');
	expect(views.freshness('stack', { state: 'missing' }, scan).state).toBe('missing');
});

test('security ranks the decisions and sorts the updates by who acts', () => {
	const found = views.security(filled().decisions!);
	expect(found).toMatchObject({ count: 2, automatic: 1, reported: 1, gap: '' });
	expect(found.items.map((i) => i.title)).toEqual(['Review example']);
	expect(found.fixes.map((f) => f.package)).toEqual(['manual']);
	expect(found.waiting.map((f) => f.package)).toEqual(['waiting']);
	const unmeasured = views.security({ ...filled().decisions!, projects: null });
	expect(unmeasured.gap).not.toBe('');
});

test('an update with an unknown route needs the owner', () => {
	const data = structuredClone(decisions);
	for (const update of data.projects[0].updates) update.route = 'new-route';
	store.put('decisions', bytes(data));
	expect(views.security(views.loadAll(store).decisions!).fixes).toHaveLength(3);
});

test('a project joins the three snapshots', () => {
	const all = filled();
	const [group] = views.projects(all, '', '').groups;
	expect(group).toMatchObject({ name: 'own' });
	expect(group!.projects).toEqual([
		{ name: 'own/auto', technologies: 1, packages: 1, findings: 1, updates: 3 },
		{ name: 'own/watched', technologies: 0, packages: 0, findings: 0, updates: 1 }
	]);
	expect(views.project(all, 'own/auto')).toMatchObject({
		findings: 1,
		technologies: [{ name: 'Alpha/UI', version: '1.0.0' }],
		packages: [{ id: 'npm:alpha', version: '1.0.0' }]
	});
	expect(views.project(all, 'own/unknown')).toBeNull();
});

test('projects filter by name, updates and findings, and the filters count the matches', () => {
	const all = filled();
	const names = (search: string, filter: string) => views.projects(all, search, filter).groups.flatMap((g) => g.projects.map((p) => p.name));
	expect(names('OWN wat', '')).toEqual(['own/watched']);
	expect(names('', 'updates')).toEqual(['own/auto', 'own/watched']);
	expect(names('', 'findings')).toEqual(['own/auto']);
	expect(names('', 'nonsense')).toHaveLength(2);
	expect(views.projects(all, 'watched', 'findings')).toMatchObject({ total: 2, count: 0, groups: [] });
	expect(views.projects(all, 'watched', '').options.map((o) => [o.value, o.count])).toEqual([['', 1], ['updates', 1], ['findings', 0]]);
});

test('technologies filter by words and verdict, and only web addresses become links', () => {
	const { stack } = filled();
	expect(views.technologies(stack!, 'PAGES alpha', '').count).toBe(1);
	expect(views.technologies(stack!, 'beta', '').count).toBe(2);
	expect(views.technologies(stack!, '', 'adopt').areas.map((a) => a.name)).toEqual([
		'User interfaces'
	]);
	const alpha = views.technology(stack!, 'Alpha/UI')!;
	expect(alpha.links).toEqual(['https://example.com/alpha']);
	expect(alpha.findings.map((f) => f.url)).toEqual(['https://example.com/GHSA-alpha', '']);
	expect(alpha.findings[0]!.fixedIn).toEqual(['1.0.1']);
	expect(views.fixedVersions('vers:generic/>=3.11.18;vers:generic/>=3.12.16')).toEqual([
		'3.11.18',
		'3.12.16'
	]);
	expect(alpha.insteadOf).toEqual([{ name: 'Beta', inferred: false, known: true }]);
	expect(alpha.connectsTo[0]!.known).toBe(false);
	expect(alpha.projects[0]!.uses).toEqual(['alpha 1.0.0']);
});

test('repositories: a match in the name comes first, and the filters count the matches', () => {
	const { stars } = filled();
	const all = views.repositories(stars!, 'alpha', '', 50);
	expect(all.rows.map((r) => r.name)).toEqual(['example/alpha', 'example/beta']);
	expect(all.options.find((o) => o.value === 'used')!.count).toBe(1);
	expect(views.repositories(stars!, '', 'unused', 50).rows[0]!.name).toBe('example/beta');
	expect(views.repositories(stars!, '', 'nonsense', 1)).toMatchObject({ count: 2 });
	expect(views.repositories(stars!, '', '', 1).rows).toHaveLength(1);
});

test('only a project and this Mac have a page, not a package manager', () => {
	const all = filled();
	const pages = views.placePages(all);
	expect(pages['own/auto']).toBe('/projects/own/auto');
	expect(pages['This Mac']).toBe('/map?at=mac%3AThis%20Mac');
	expect(pages['Homebrew']).toBeUndefined();
	for (const name of Object.keys(pages)) if (name !== 'This Mac') expect(views.project(all, name)).toBeTruthy();
});

test('packages filter by kind, project and state', () => {
	const { stars } = filled();
	const names = (filters: Partial<{ state: string; kind: string; project: string }>) =>
		views
			.packages(stars!, '', { state: '', kind: '', project: '', ...filters }, 50)
			.rows.map((r) => r.name);
	expect(names({})).toEqual(['alpha', 'delta']);
	expect(names({ kind: 'brew' })).toEqual(['delta']);
	expect(names({ project: 'own/auto' })).toEqual(['alpha']);
	expect(names({ state: 'findings' })).toEqual(['alpha']);
	expect(names({ state: 'mixed' })).toEqual(['alpha']);
	expect(names({ state: 'undecided' })).toEqual(['delta']);
	const [alpha] = views.packages(stars!, 'alpha', { state: '', kind: '', project: '' }, 50).rows;
	expect(alpha).toMatchObject({ findings: 2, urgent: 1 });
});

test('a package page joins only what the snapshots state', () => {
	filled();
	const outdated = [{ name: 'delta', kind: 'formula', current: '3', latest: '4' }];
	const machine = (more: object) => store.put('machine', bytes({ schema_version: 1, generated: new Date().toISOString(), ...more }));
	const detail = (id: string) => views.packageDetail(views.loadAll(store), id);
	expect(detail('brew:delta')).toMatchObject({ byName: true, technology: null, homebrew: { checked: false, latest: '' } });
	machine({ outdated });
	const all = views.loadAll(store);
	expect(detail('brew:delta')).toMatchObject({ projects: 0, findings: [], homebrew: { checked: true, current: '3', latest: '4' } });
	// A cask with the name of a formula is another package.
	machine({ outdated: [{ ...outdated[0], kind: 'cask' }] });
	expect(detail('brew:delta')).toMatchObject({ homebrew: { checked: true, latest: '' } });

	const alpha = detail('npm:alpha')!;
	expect(alpha).toMatchObject({ projects: 1, homebrew: null, found: 2, technology: { name: 'Alpha/UI', because: 'It is small' } });
	// The finding names version 1.0.0 in the project, so it never lands on the copy of this Mac.
	expect(alpha.findings.map(({ at, version }) => [at, version])).toEqual([['own/auto', '1.0.0'], ['own/auto', '1.0.0']]);
	expect(alpha.findings.map(({ url }) => url)).toEqual(['https://example.com/GHSA-alpha', '']);
	expect(detail('npm:gone')).toBeNull();

	const filter = { state: 'updates', kind: '', project: '' };
	const ready = views.packages(all.stars!, '', filter, 50, views.brewUpdates(all.machine));
	expect(ready.rows.map((r) => [r.id, r.latest])).toEqual([['brew:delta', '4']]);
	expect(ready.options.map((o) => o.value)).toContain('updates');
	// Without an answer from Homebrew there is no such filter, instead of an empty one.
	expect(views.packages(all.stars!, '', filter, 50).options.map((o) => o.value)).not.toContain('updates');
});

test('an update belongs to a package only when the project uses one of this name', () => {
	filled();
	const update = { package: 'alpha', current: '1.0.0', latest: '1.0.1', severity: 'high', vuln: '', route: 'you', reason: '' };
	const project = (name: string) => ({ name, policy: 'manual', updates: [update] });
	const all = views.loadAll(store);
	all.decisions = { ...all.decisions!, projects: [project('own/auto'), project('own/other')] };
	expect(views.packageDetail(all, 'npm:alpha')!.updates.map((u) => u.at)).toEqual(['own/auto']);
	const twin = { ...all.stars!.packages[0]!, id: 'pypi:alpha', kind: 'pypi' };
	all.stars = { ...all.stars!, packages: [...all.stars!.packages, twin] };
	expect(views.packageDetail(all, 'npm:alpha')!.updates).toEqual([]);
});

test('a vault without projects has no tasks, and a missing vault is an error', () => {
	const vault = mkdtempSync(join(tmpdir(), 'sjel-snapshots-'));
	expect(projectTasks(vault).tasks).toEqual([]);
	expect(() => projectTasks(join(vault, 'gone'))).toThrow();
});
