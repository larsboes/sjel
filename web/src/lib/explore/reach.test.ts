import { expect, test } from 'bun:test';
import { byArea, madeFrom, reach, similar, survey, templatesOf, toolsOf } from './reach.js';
import type { ExploreLink, ExploreNode } from './types.js';

const FOLDERS: Record<string, string> = { own: 'My projects', clients: 'Client work', forks: 'Forks' };
const project = (name: string): ExploreNode => ({ id: 'project:' + name, kind: 'project', label: name.split('/')[1]!, detail: name, group: FOLDERS[name.split('/')[0]!] });
const technology = (name: string, group = 'Data'): ExploreNode => ({ id: 'technology:' + name, kind: 'technology', label: name, detail: '', group });
const pack = (name: string): ExploreNode => ({ id: 'package:npm:' + name, kind: 'package', label: name, detail: '', group: 'npm' });
const link = (from: string, to: string, relation: ExploreLink['relation'], version = ''): ExploreLink => ({ from, to, relation, label: '', version });
const uses = (name: string, to: string, version = '') => link('project:' + name, to, 'uses', version);

/** Amber has two packages. Birch works with Amber, Cedar with Birch, and Amber with Cedar, which closes a circle. */
const nodes = [
	project('own/mill'), project('own/pond'), project('clients/bakery'), project('clients/harbour'), project('forks/kite'), project('own/quiet'),
	{ id: 'mac:This Mac', kind: 'mac', label: 'This Mac', detail: '', group: 'Devices' },
	technology('Amber', 'User interfaces'), technology('Birch'), technology('Cedar'), pack('amber'), pack('amber-kit'), pack('loose'),
	{ id: 'template:Starter', kind: 'template', label: 'Starter', detail: '', group: 'Templates' },
	{ id: 'finding:F-1', kind: 'finding', label: 'F-1', detail: '' }
];
const links = [
	link('technology:Amber', 'package:npm:amber', 'includes'), link('technology:Amber', 'package:npm:amber-kit', 'includes'),
	link('technology:Birch', 'technology:Amber', 'connects'), link('technology:Cedar', 'technology:Birch', 'connects'), link('technology:Amber', 'technology:Cedar', 'connects'),
	uses('own/mill', 'technology:Amber', '1.0'), uses('own/mill', 'package:npm:amber', '1.0'), uses('own/mill', 'package:npm:amber-kit', '2.0'), uses('own/mill', 'package:npm:loose', '7'),
	uses('own/pond', 'technology:Amber', '1.1'), uses('own/pond', 'package:npm:amber', '1.1'),
	uses('clients/bakery', 'technology:Birch', '3'), uses('clients/harbour', 'technology:Cedar', '4'), uses('forks/kite', 'technology:Amber'),
	link('mac:This Mac', 'package:npm:loose', 'uses', '7'),
	link('template:Starter', 'technology:Amber', 'uses'), link('template:Starter', 'technology:Birch', 'uses'),
	link('project:own/mill', 'template:Starter', 'madeFrom'), link('project:own/quiet', 'template:Starter', 'madeFrom'),
	link('finding:F-1', 'package:npm:amber', 'affects'), link('finding:F-1', 'project:own/pond', 'foundIn')
];
const s = survey(nodes, links);
const shown = (id: string, limit: number) =>
	reach(s, id, limit).groups.map((g) => [g.title, ...g.entries.map((e) => [e.node.label, ...e.through.map((t) => t.label)].join(' < '))]);

test('a tool reaches its own users first, by folder, with the packages and versions they have', () => {
	const found = reach(s, 'technology:Amber', 0);
	expect(shown('technology:Amber', 0)).toEqual([['My projects', 'mill', 'pond'], ['Forks', 'kite'], ['Templates', 'Starter']]);
	expect(found.groups[0]!.entries[0]).toMatchObject({ version: '1.0', parts: [{ label: 'amber', version: '1.0' }, { label: 'amber-kit', version: '2.0' }] });
	// The bakery has Birch. The quiet project has no measured tools, so its template speaks for it.
	expect(found).toMatchObject({ direct: 4, possible: 0, beyond: 2 });
});

test('each further tool is one step, and tools in a circle end the search', () => {
	expect(shown('technology:Amber', 1)).toEqual([['My projects', 'mill', 'pond', 'quiet < Starter'], ['Client work', 'bakery < Birch'], ['Forks', 'kite'], ['Templates', 'Starter']]);
	expect(reach(s, 'technology:Amber', 1)).toMatchObject({ direct: 4, possible: 2, beyond: 1 });
	const all = reach(s, 'technology:Amber', 2);
	expect(all.groups[1]!.entries.map((e) => [e.node.label, e.version, e.through.map((t) => t.label)])).toEqual([['bakery', '3', ['Birch']], ['harbour', '4', ['Birch', 'Cedar']]]);
	expect(all.beyond).toBe(0);
	expect(reach(s, 'technology:Amber', 40)).toEqual(all);
	expect(all.ways).toContainEqual(['technology:Amber', 'technology:Birch', 'technology:Cedar', 'project:clients/harbour']);
});

test('a package does not reach a project that is known to have only other packages of the technology', () => {
	expect(shown('package:npm:amber-kit', 0)).toEqual([['My projects', 'mill']]);
	// The pond has only amber. Nobody knows which part the kite has.
	expect(shown('package:npm:amber-kit', 1)).toEqual([['My projects', 'mill'], ['Forks', 'kite < Amber'], ['Templates', 'Starter < Amber']]);
	expect(shown('package:npm:loose', 2)).toEqual([['My projects', 'mill'], ['Devices', 'This Mac']]);
});

test('only a tool that the inventory has reaches something', () => {
	for (const id of ['', 'technology:Gone', 'project:own/mill']) expect(reach(s, id, 2)).toEqual({ groups: [], direct: 0, possible: 0, beyond: 0, ways: [] });
});

test('a project has each tool once, by area, with the findings in this project only', () => {
	const areas = (id: string) => byArea(toolsOf(s, id)).map((g) => [g.title, ...g.entries.map((t) => t.node.label)]);
	expect(areas('project:own/mill')).toEqual([['User interfaces', 'Amber'], ['Other packages', 'loose']]);
	expect(toolsOf(s, 'project:own/pond').map((t) => t.findings.map((f) => f.label))).toEqual([['F-1']]);
	expect(toolsOf(s, 'project:own/mill').flatMap((t) => t.findings)).toEqual([]);
	expect(toolsOf(s, 'project:own/quiet')).toEqual([]);
});

test('the projects that share the most tools come first, without this Mac and the template', () => {
	const more = survey(nodes, [...links, uses('own/pond', 'package:npm:loose')]);
	expect(similar(more, 'project:own/mill', 5).map((o) => [o.node.label, o.shared])).toEqual([['pond', 2], ['kite', 1]]);
	expect(similar(more, 'project:own/mill', 1)).toHaveLength(1);
});

test('a project shows what it added to its template and what it lacks, and says when nobody knows', () => {
	const [mill] = templatesOf(s, 'project:own/mill');
	expect(mill).toMatchObject({ known: true, same: 1 });
	expect([mill!.added, mill!.missing].map((list) => list.map((t) => t.node.label))).toEqual([['loose'], ['Birch']]);
	expect(madeFrom(s, 'template:Starter').map((g) => [g.title, ...g.entries.map((d) => [d.node.label, d.known])])).toEqual([['My projects', ['mill', true], ['quiet', false]]]);
	expect(templatesOf(s, 'project:own/pond')).toEqual([]);
});

test('templates report version differences for shared tools', () => {
	const withVersions = survey(nodes, [
		...links.filter((l) => !(l.from === 'template:Starter' && l.to === 'technology:Amber')),
		link('template:Starter', 'technology:Amber', 'uses', '2.0')
	]);
	const [mill] = templatesOf(withVersions, 'project:own/mill');
	expect(mill!.versions).toEqual([{ node: nodes[7]!, project: 'amber 1.0, amber-kit 2.0', template: '2.0' }]);
});
