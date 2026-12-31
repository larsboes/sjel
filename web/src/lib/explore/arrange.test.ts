import { expect, test } from 'bun:test';
import { arrange, sections } from './arrange.js';
import type { ExploreLink, ExploreNode } from './types.js';

const node = (id: string, kind: string, group = ''): ExploreNode => ({ id, kind, label: id, detail: '', group });
const link = (from: string, to: string, relation: ExploreLink['relation'] = 'uses'): ExploreLink => ({ from, to, relation, label: '' });
const nodes = [
	node('mill', 'project', 'My projects'), node('pond', 'project', 'My projects'), node('bakery', 'project', 'Client work'), node('mac', 'mac', 'Devices'),
	node('starter', 'template', 'Templates'), node('Amber', 'technology', 'User interfaces'), node('Birch', 'technology', 'Data'), node('Cedar', 'technology', 'Data'),
	node('amber-kit', 'package', 'npm'), node('loose', 'package', 'npm')
];
const links = [
	link('Amber', 'amber-kit', 'includes'), link('mill', 'Amber'), link('pond', 'Amber'), link('bakery', 'Birch'), link('mill', 'Birch'),
	link('starter', 'Cedar'), link('mac', 'loose'), link('bakery', 'amber-kit')
];
const titles = (by: 'area' | 'folder') => {
	const regions = arrange(nodes, links, by)!;
	return sections(nodes, regions).map((s) => [s.title, ...s.nodes.map((n) => n.id)]);
};

test('the kinds are the arrangement that the graph has by itself', () => expect(arrange(nodes, links, 'kind')).toBeUndefined());

test('by area a package stands with its technology, and the projects keep their folders inside', () => {
	expect(titles('area')).toEqual([
		['Projects', 'mill', 'pond', 'bakery'], ['Templates', 'starter'], ['Data', 'Birch', 'Cedar'], ['User interfaces', 'Amber', 'amber-kit'], ['Other packages', 'loose'], ['Devices', 'mac']
	]);
	expect(arrange(nodes, links, 'area')!.get('bakery')).toEqual({ title: 'Projects', part: 'Client work' });
});

test('by folder a tool of one folder stands there, and a tool of several is shared', () => {
	expect(titles('folder')).toEqual([
		['Templates', 'starter'], ['My projects', 'mill', 'pond', 'Amber'], ['Client work', 'bakery', 'amber-kit'], ['Shared tools', 'Birch'], ['Not in a project', 'Cedar', 'loose'], ['Devices', 'mac']
	]);
});
