import { expect, test } from 'bun:test';
import { blastRadius } from './impact.js';
import type { ExploreLink, ExploreNode } from './types.js';

const node = (id: string, kind: string, label = id, extra: Partial<ExploreNode> = {}): ExploreNode => ({
	id,
	kind,
	label,
	detail: '',
	...extra
});

test('traces a finding across package, project, task, and goal layers', () => {
	const nodes: ExploreNode[] = [
		node('finding:f1', 'finding', 'CVE-1', { urgent: true }),
		node('package:npm:a', 'package', 'a'),
		node('project:own/app', 'project', 'app'),
		node('task:t1', 'task', 'Patch a'),
		node('goal:g1', 'goal', 'Ship safely'),
		node('funding:life', 'funding', 'Goal funding'),
		node('country:de', 'country', 'Germany')
	];
	const links: ExploreLink[] = [
		{ from: 'finding:f1', to: 'package:npm:a', relation: 'affects', label: 'Affects' },
		{ from: 'project:own/app', to: 'package:npm:a', relation: 'uses', label: 'Uses' },
		{ from: 'task:t1', to: 'project:own/app', relation: 'project', label: 'Part of' },
		{ from: 'task:t1', to: 'goal:g1', relation: 'goal', label: 'Step towards' },
		{ from: 'goal:g1', to: 'funding:life', relation: 'funding', label: 'Has a funding target' }
	];
	const result = blastRadius(nodes, links, 'finding:f1', 5);
	expect(result.items.map((i) => i.id)).toEqual(['package:npm:a', 'project:own/app', 'task:t1', 'goal:g1', 'funding:life']);
	expect(result.ways.find((w) => w.at(-1) === 'goal:g1')).toEqual(['finding:f1', 'package:npm:a', 'project:own/app', 'task:t1', 'goal:g1']);
	expect(result.layers.map((l) => l.layer)).toContain('Goals');
	expect(result.layers.map((l) => l.layer)).toContain('Finance');
});

test('skips mega-hubs like country and respects maxHops', () => {
	const nodes: ExploreNode[] = [
		node('trip:t1', 'trip', 'Lisbon'),
		node('place:p1', 'place', 'Station'),
		node('country:pt', 'country', 'Portugal'),
		node('place:p2', 'place', 'Unrelated')
	];
	const links: ExploreLink[] = [
		{ from: 'trip:t1', to: 'place:p1', relation: 'stop', label: 'Stop 1' },
		{ from: 'place:p1', to: 'country:pt', relation: 'country', label: 'In country' },
		{ from: 'place:p2', to: 'country:pt', relation: 'country', label: 'In country' }
	];
	const result = blastRadius(nodes, links, 'trip:t1', 3);
	expect(result.items.map((i) => i.id)).toEqual(['place:p1']);
});

test('traces room to stored gear to active trip packing list', () => {
	const nodes: ExploreNode[] = [
		node('room:office', 'room', 'Office'),
		node('gear:cam', 'gear', 'Camera'),
		node('trip:alps', 'trip', 'Alps')
	];
	const links: ExploreLink[] = [
		{ from: 'gear:cam', to: 'room:office', relation: 'room', label: 'Stored in' },
		{ from: 'trip:alps', to: 'gear:cam', relation: 'packing', label: 'Packing list' }
	];
	const result = blastRadius(nodes, links, 'room:office', 2);
	expect(result.items.map((i) => i.id)).toEqual(['gear:cam', 'trip:alps']);
});
