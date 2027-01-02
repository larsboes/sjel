import type { ExploreLink, ExploreNode } from './types.js';

export type ThreadStage = {
	key: 'pins' | 'projects' | 'tasks' | 'calendar' | 'funding';
	label: string;
	nodes: ExploreNode[];
	href?: string;
};

const DATE_PATTERN = /\b\d{4}-\d{2}-\d{2}\b/;

/** Extract an ISO date if present on a node's `start` or `detail`. */
function dateOf(node: ExploreNode): string | null {
	if (node.start && DATE_PATTERN.test(node.start)) return node.start.match(DATE_PATTERN)![0];
	const match = node.detail.match(DATE_PATTERN);
	return match ? match[0] : null;
}

/**
 * Builds the ordered Goal-to-reality thread from existing Explore nodes and links:
 * Pins → Goal → Projects → Tasks → Calendar dates → Funding target.
 * Never carries euro amounts into Explore.
 */
export function goalThread(nodes: ExploreNode[], links: ExploreLink[], goalId: string): ThreadStage[] {
	const byId = new Map(nodes.map((n) => [n.id, n]));
	const goal = byId.get(goalId);
	if (!goal || goal.kind !== 'goal') return [];

	const pins: ExploreNode[] = [];
	const projects: ExploreNode[] = [];
	const tasks: ExploreNode[] = [];
	const funding: ExploreNode[] = [];
	const seen = new Set<string>();

	const push = (list: ExploreNode[], node: ExploreNode | undefined) => {
		if (!node || seen.has(node.id)) return;
		seen.add(node.id);
		list.push(node);
	};

	for (const edge of links) {
		if (edge.from === goalId && edge.relation === 'pin') push(pins, byId.get(edge.to));
		if (edge.to === goalId && edge.relation === 'goal') {
			const source = byId.get(edge.from);
			if (source?.kind === 'project') push(projects, source);
			if (source?.kind === 'task') push(tasks, source);
		}
		if (edge.from === goalId && edge.relation === 'funding') push(funding, byId.get(edge.to));
	}

	// Include open tasks belonging to linked projects as second-hop execution items.
	const projectIds = new Set(projects.map((p) => p.id));
	for (const edge of links) {
		if (edge.relation === 'project' && projectIds.has(edge.to)) {
			const task = byId.get(edge.from);
			if (task?.kind === 'task') push(tasks, task);
		}
	}

	const dated = tasks
		.map((task) => ({ task, date: dateOf(task) }))
		.filter((entry): entry is { task: ExploreNode; date: string } => Boolean(entry.date))
		.sort((a, b) => a.date.localeCompare(b.date));

	const stages: ThreadStage[] = [];
	if (pins.length) stages.push({ key: 'pins', label: 'Pins', nodes: pins, href: '/life/board?goal=' + encodeURIComponent(goalId.replace(/^goal:/, '')) });
	if (projects.length) stages.push({ key: 'projects', label: 'Projects', nodes: projects });
	if (tasks.length) stages.push({ key: 'tasks', label: 'Tasks', nodes: tasks });
	if (dated.length) {
		stages.push({
			key: 'calendar',
			label: 'Dates',
			nodes: dated.map(({ task, date }) => ({ ...task, detail: date })),
			href: '/calendar?view=week&date=' + dated[0]!.date
		});
	}
	if (funding.length) stages.push({ key: 'funding', label: 'Funding', nodes: funding, href: '/finance/investments#funding' });
	return stages;
}
