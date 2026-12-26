import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { SnapshotName } from '#lib/server/overview/schemas.js';
import { SnapshotStore } from '#lib/server/overview/snapshots.js';
import { loadAll, type Freshness } from '#lib/server/overview/views.js';
import { decisions, stack, stars } from '../../../../test/fixtures.js';
import { matchesExample } from '../../../../test/phone/example.js';
import { projectsCopy } from './projects.js';

const now = Date.parse('2030-07-01T10:00:00Z');
let folder: string;
let store: SnapshotStore;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-projects-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));

const put = (files: Partial<Record<SnapshotName, unknown>>) => {
	for (const [name, value] of Object.entries(files)) store.put(name as SnapshotName, new TextEncoder().encode(JSON.stringify(value)));
	return projectsCopy(loadAll(store), now);
};
const task = (project: string, name: string, more: object = {}) => ({ path: `Projects/${project}/Tasks/${name}.md`, priority: 2, doing: false, due: null, ...more });
const tasks = (...list: object[]) => ({ schema_version: 1, generated: '2030-07-01T09:00:00Z', tasks: list });
const update = (name: string, route: string) => ({ package: name, current: '1.0.0', latest: '2.0.0', severity: 'high', vuln: '', route, reason: '' });
const project = (name: string, ...updates: object[]) => ({ name, policy: 'manual', updates });

test('without a snapshot there are no projects and no source, and the answer says so', () => {
	const { schema, saved_at, sources, projects } = put({});
	expect([schema, saved_at, projects]).toEqual([1, now, []]);
	expect(sources.map(({ name, state, at }) => [name, state, at])).toEqual([
		['stack', 'missing', null], ['stars', 'missing', null], ['decisions', 'missing', null], ['tasks', 'missing', null]
	]);
});

test('what nobody measured is null and not an empty list', () => {
	expect(put({ decisions: { ...decisions, projects: [project('own/app')] } }).projects).toEqual([
		{ name: 'own/app', group: 'own', technologies: 0, packages: 0, policy: 'manual', updates: [], findings: null, tasks: null }
	]);
	expect(put({ decisions: { ...decisions, projects: null }, stack, tasks: tasks() }).projects).toMatchObject([
		{ name: 'own/auto', updates: null, findings: { count: 2 }, tasks: [] }
	]);
});

test('a task goes to the one repository with the name of its folder, and is never lost', () => {
	const { projects } = put({
		decisions: { ...decisions, projects: ['own/data-kit', 'own/app', 'clients/app', 'tool'].map((name) => project(name)) },
		tasks: tasks(task('Data Kit', 'Sort'), task('App', 'Unclear'), task('Tool', 'Oil'), task('Garden', 'Water', { due: '2030-07-01', doing: true }))
	});
	expect(projects.map(({ name, group, tasks }) => [name, group, tasks?.map(({ title }) => title)])).toEqual([
		['App', 'Vault', ['Unclear']],
		['clients/app', 'clients', []],
		['Garden', 'Vault', ['Water']],
		['own/app', 'own', []],
		['own/data-kit', 'own', ['Sort']],
		['tool', '', ['Oil']]
	]);
	expect(projects.find(({ name }) => name === 'Garden')!.tasks).toEqual([
		{ title: 'Water', url: 'obsidian://open?vault=Vault&file=Projects%2FGarden%2FTasks%2FWater.md', due: '2030-07-01', doing: true }
	]);
});

test('an update with an unknown route needs the owner, like on the Security page', () => {
	const [only] = put({ decisions: { ...decisions, projects: [project('own/app', ...['automatic', 'upstream', 'report', 'you', 'new'].map((route) => update(route, route)))] } }).projects;
	expect(only!.updates!.filter(({ needs_you }) => needs_you).map((one) => one.package)).toEqual(['you', 'new']);
});

test('findings are listed once, the urgent ones first, and only with a web address', () => {
	const [first] = stack.technologies;
	const finding = first!.findings[0]!;
	const technology = (name: string, findings: object[]) => ({ ...first, name, findings, projects: [{ ...first!.projects[0]!, findings: 5 }] });
	const { projects } = put({
		stack: {
			...stack,
			technologies: [
				technology('One', [{ ...finding, urgent: false, severity: 'low', vuln: 'L' }, { ...finding, url: 'javascript:alert(1)' }]),
				technology('Two', [finding, { ...finding, urgent: false, vuln: 'H' }, { ...finding, target: 'brew/alpha', project: '', vuln: 'B' }])
			]
		}
	});
	const { count, items } = projects.find(({ name }) => name === 'own/auto')!.findings!;
	expect([count, items.map(({ vuln }) => vuln)]).toEqual([5, ['GHSA-alpha', 'H', 'L']]);
	expect(items[0]).toMatchObject({ fixed_in: ['1.0.1'], url: 'https://example.com/GHSA-alpha' });
	// Nothing in the scan is lost, also when no project owns it.
	expect(put({}).other_findings!.map(({ place, vuln }) => [place, vuln])).toEqual([['brew/alpha', 'B']]);
	expect(put({ stack: { ...stack, technologies: [technology('One', [{ ...finding, url: 'javascript:alert(1)' }])] } }).projects[0]!.findings!.items[0]!.url).toBe('');
});

test('the security part has the decisions, and is null without a scan', () => {
	expect(put({ stack }).security).toBeNull();
	const { security } = put({ decisions: { ...decisions, scan_errors: 2, projects: [project('own/app', update('alpha', 'you'), update('beta', 'upstream'), update('gamma', 'automatic'))] } });
	expect(security).toMatchObject({ automatic: 1, reported: 0, fixes: [{ package: 'alpha', projects: ['own/app'] }], waiting: [{ package: 'beta' }] });
	expect(security!.decisions).toHaveLength(decisions.action_items.length);
	expect(security!.gap).toContain('incomplete');
});

test('the example that the native apps read', async () => {
	const [alpha, beta] = stack.technologies;
	const brew = { ...alpha!.findings[0]!, target: 'brew/delta', project: '', package: 'delta', urgent: false, vuln: 'GHSA-delta' };
	const answer = put({
		stack: { ...stack, technologies: [alpha, { ...beta, findings: [brew] }] }, stars,
		decisions: { ...decisions, scope_times: {}, projects: [project('own/auto', update('alpha', 'you'), update('beta', 'automatic')), project('clients/site')] },
		tasks: tasks(task('Auto', 'Check the brakes', { doing: true, due: '2030-06-30' }), task('Garden', 'Water the herbs'))
	});
	// The state depends on the day of the test.
	const states: Record<string, Freshness['state']> = { stack: 'old', stars: 'ok', decisions: 'old', tasks: 'ok' };
	await matchesExample('projects', { ...answer, sources: answer.sources.map((source) => ({ ...source, state: states[source.name] })) });
});
