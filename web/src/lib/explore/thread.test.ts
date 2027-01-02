import { expect, test } from 'bun:test';
import { goalThread } from './thread.js';
import type { ExploreLink, ExploreNode } from './types.js';

const node = (id: string, kind: string, label = id, extra: Partial<ExploreNode> = {}): ExploreNode => ({
	id,
	kind,
	label,
	detail: '',
	...extra
});

test('assembles pins, projects, tasks, calendar dates, and funding without amounts', () => {
	const nodes: ExploreNode[] = [
		node('goal:g1', 'goal', 'Save and ship'),
		node('pin:p1', 'pin', 'Studio desk'),
		node('project:own/sjel', 'project', 'Sjel'),
		node('task:t1', 'task', 'Wire thread', { detail: 'Open · 2027-01-12' }),
		node('task:t2', 'task', 'Ship release'),
		node('funding:life', 'funding', 'Goal funding', { href: '/finance/investments#funding' })
	];
	const links: ExploreLink[] = [
		{ from: 'goal:g1', to: 'pin:p1', relation: 'pin', label: 'On board' },
		{ from: 'project:own/sjel', to: 'goal:g1', relation: 'goal', label: 'Step towards' },
		{ from: 'task:t1', to: 'project:own/sjel', relation: 'project', label: 'Part of' },
		{ from: 'task:t2', to: 'goal:g1', relation: 'goal', label: 'Step towards' },
		{ from: 'goal:g1', to: 'funding:life', relation: 'funding', label: 'Has a funding target' }
	];
	const thread = goalThread(nodes, links, 'goal:g1');
	expect(thread.map((s) => s.key)).toEqual(['pins', 'projects', 'tasks', 'calendar', 'funding']);
	expect(thread.find((s) => s.key === 'tasks')?.nodes.map((n) => n.id)).toEqual(['task:t2', 'task:t1']);
	expect(thread.find((s) => s.key === 'calendar')?.href).toBe('/calendar?view=week&date=2027-01-12');
	expect(thread.find((s) => s.key === 'funding')?.href).toBe('/finance/investments#funding');
});

test('returns empty for non-goal nodes', () => {
	expect(goalThread([node('trip:1', 'trip')], [], 'trip:1')).toEqual([]);
});
