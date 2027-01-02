import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { stack, stars } from '../../../../test/fixtures.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { loadAll } from '../overview/views.js';
import { repositoriesIn, workshop } from './workshop.js';

let folder: string, store: SnapshotStore;
const put = (name: 'stack' | 'stars' | 'templates', data: object) => store.put(name, Buffer.from(JSON.stringify(data)));
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'workshop-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));
const read = (...repositories: string[]) => workshop(loadAll(store), store, repositories);

const [alpha, beta] = stack.technologies;
const use = (name: string, findings = 0) => ({ name, findings, uses: [{ id: 'npm:alpha', folder: '', spec: '', versions: ['1.0.0'] }] });
const finding = (project: string, severity: string, urgent = false) => ({ ...alpha!.findings[0]!, target: project, project, severity, urgent, vuln: `V-${project}-${severity}` });

test('a project without a repository has nothing, and an unknown scan is not an empty one', () => {
	expect(read()).toBeNull();
	put('stars', { ...stars, packages: [{ ...stars.packages[1], uses: [{ by: 'own/pond', version: '3' }] }] });
	expect(read('own/pond')).toMatchObject({ found: null, findings: [], repositories: [{ name: 'own/pond', href: '/projects/own/pond' }] });
});

test('the tools and findings of several repositories stand together, the worst first', () => {
	put('stars', { ...stars, packages: [] });
	put('stack', { ...stack, technologies: [
		{ ...alpha, projects: [use('Bakery/site', 3), use('Bakery/shop', 1), use('own/pond')], findings: [finding('Bakery/site', 'low'), finding('Bakery/site', 'high'), finding('Bakery/shop', 'medium', true), finding('own/pond', 'critical')] },
		{ ...beta, projects: [use('Bakery/shop'), use('own/pond')] },
		{ ...beta, name: 'Gamma', projects: [use('Bakery/shop')] }
	] });
	const found = read('Bakery/shop', 'Bakery/site')!;
	expect(found.findings.map(({ name, count, items }) => [name, count, items.map(({ severity }) => severity)])).toEqual([
		['Bakery/shop', 1, ['medium']],
		['Bakery/site', 3, ['high', 'low']]
	]);
	expect([found.found, found.urgent]).toEqual([4, 1]);
	expect(found.tools.map(({ title, tools }) => [title, tools.map(({ name, findings }) => [name, findings])])).toEqual([
		['Data', [['Beta', 0], ['Gamma', 0]]],
		['User interfaces', [['Alpha/UI', 3]]]
	]);
	expect(found.shared.map(({ name, here, others }) => [name, here, others])).toEqual([['Alpha/UI', 2, ['own/pond']]]);
	expect(found.elsewhere.map(({ name, others }) => [name, others])).toEqual([['Beta', ['own/pond']]]);
});

test('a template says what each repository added or lacks, and names a project that no snapshot has', () => {
	put('stars', stars);
	put('stack', stack);
	put('templates', { schema_version: 1, generated: '2030-01-01T12:00:00', templates: [{ name: 'Starter', uses: ['Beta'], projects: ['own/auto', 'clients/bakery'] }] });
	expect(repositoriesIn(loadAll(store), store).names).toEqual(['own/auto', 'clients/bakery']);
	expect(read('own/auto', 'clients/bakery')).toMatchObject({
		repositories: [{ href: '/projects/own/auto' }, { name: 'clients/bakery', href: '' }],
		templates: [{ repository: 'own/auto', name: 'Starter', known: true, same: 0, added: ['Alpha/UI'], missing: ['Beta'] }, { repository: 'clients/bakery', known: false }]
	});
});

test('a shared tool with another version than the template says both', () => {
	put('stars', stars);
	const use = (name: string, version: string) => ({ name, findings: 0, uses: [{ id: 'npm:alpha', folder: '', spec: version, versions: [version] }] });
	const [alpha, ...rest] = stack.technologies;
	put('stack', { ...stack, technologies: [{ ...alpha!, projects: [use('own/auto', '1.0.0'), use('own/starter', '2.0.0')] }, ...rest] });
	put('templates', { schema_version: 1, generated: '2030-01-01T12:00:00', templates: [{ name: 'Starter', source: 'own/starter', projects: ['own/auto'] }] });
	const { versions } = read('own/auto')!.templates[0]!;
	expect(versions).toHaveLength(1);
	expect(versions[0]).toMatchObject({ name: alpha!.name });
	expect(versions[0]!.project).toContain('1.0.0');
	expect(versions[0]!.template).toContain('2.0.0');
});
