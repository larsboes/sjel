import { categoryOf } from './graph.js';
import type { ExploreLink, ExploreNode } from './types.js';

export type ImpactItem = {
	id: string;
	node: ExploreNode;
	hop: number;
	/** Label of the link that reached this node. */
	via: string;
	/** Layer group, matching Explore's categories. */
	layer: string;
	/** Shortest path from root to this node (inclusive). */
	path: string[];
};

export type ImpactResult = {
	root: string;
	items: ImpactItem[];
	/** Grouped by layer name for calm display. */
	layers: { layer: string; items: ImpactItem[] }[];
	/** Shortest paths from root to each reached node, ready for `<Space {ways}>`. */
	ways: string[][];
	urgentCount: number;
};

/** Mega-hubs that would connect unrelated items if traversed during blast radius. */
const SKIP_KINDS = new Set(['country', 'city', 'circle']);

/**
 * Computes directed downstream impact ("what stops or is affected if X fails/changes")
 * across Technology, Life, Things, Places, and Finance layers in Explore.
 */
export function blastRadius(
	nodes: ExploreNode[],
	links: ExploreLink[],
	root: string,
	maxHops = 3
): ImpactResult {
	const byId = new Map(nodes.map((n) => [n.id, n]));
	if (!root || !byId.has(root)) {
		return { root, items: [], layers: [], ways: [], urgentCount: 0 };
	}

	const out = new Map<string, ExploreLink[]>();
	const inc = new Map<string, ExploreLink[]>();
	for (const edge of links) {
		if (!byId.has(edge.from) || !byId.has(edge.to)) continue;
		const o = out.get(edge.from);
		if (o) o.push(edge);
		else out.set(edge.from, [edge]);
		const i = inc.get(edge.to);
		if (i) i.push(edge);
		else inc.set(edge.to, [edge]);
	}

	function nextSteps(id: string): { id: string; label: string }[] {
		const node = byId.get(id);
		if (!node) return [];
		const outgoing = out.get(id) ?? [];
		const incoming = inc.get(id) ?? [];
		const steps: { id: string; label: string }[] = [];

		switch (node.kind) {
			case 'finding':
				for (const e of outgoing) if (e.relation === 'affects' || e.relation === 'foundIn') steps.push({ id: e.to, label: e.label });
				break;
			case 'package':
			case 'technology':
				for (const e of incoming) if (e.relation === 'uses' || e.relation === 'includes' || e.relation === 'about') steps.push({ id: e.from, label: e.label });
				for (const e of outgoing) if (e.relation === 'connects') steps.push({ id: e.to, label: e.label });
				break;
			case 'template':
				for (const e of incoming) if (e.relation === 'madeFrom') steps.push({ id: e.from, label: e.label });
				break;
			case 'mac':
				for (const e of outgoing) if (e.relation === 'uses') steps.push({ id: e.to, label: e.label });
				for (const e of incoming) if (e.relation === 'foundIn') steps.push({ id: e.from, label: e.label });
				break;
			case 'project':
				for (const e of incoming) if (e.relation === 'project' || e.relation === 'keptIn') steps.push({ id: e.from, label: e.label });
				for (const e of outgoing) if (e.relation === 'goal' || e.relation === 'reference') steps.push({ id: e.to, label: e.label });
				break;
			case 'task':
				for (const e of outgoing) if (e.relation === 'goal' || e.relation === 'delivery') steps.push({ id: e.to, label: e.label });
				break;
			case 'goal':
				for (const e of outgoing) if (e.relation === 'funding' || e.relation === 'pin' || e.relation === 'reference') steps.push({ id: e.to, label: e.label });
				for (const e of incoming) if (e.relation === 'goal') steps.push({ id: e.from, label: e.label });
				break;
			case 'room':
			case 'flat':
			case 'scan':
				for (const e of incoming) if (e.relation === 'room' || e.relation === 'object' || e.relation === 'flat' || e.relation === 'scan') steps.push({ id: e.from, label: e.label });
				for (const e of outgoing) if (e.relation === 'scan') steps.push({ id: e.to, label: e.label });
				break;
			case 'gear':
				for (const e of incoming) if (e.relation === 'packing' || e.relation === 'pieces' || e.relation === 'container') steps.push({ id: e.from, label: e.label });
				break;
			case 'trip':
				for (const e of outgoing) if (['stop', 'packing', 'companion', 'alternative'].includes(e.relation)) steps.push({ id: e.to, label: e.label });
				for (const e of incoming) if (e.relation === 'film' || e.relation === 'considered') steps.push({ id: e.from, label: e.label });
				break;
			case 'place':
			case 'event':
			case 'film':
				for (const e of incoming) if (['stop', 'visit', 'venue', 'film', 'delivery', 'meeting'].includes(e.relation)) steps.push({ id: e.from, label: e.label });
				for (const e of outgoing) if (['film', 'considered', 'venue'].includes(e.relation)) steps.push({ id: e.to, label: e.label });
				break;
			default:
				for (const e of outgoing) steps.push({ id: e.to, label: e.label });
				for (const e of incoming) steps.push({ id: e.from, label: e.label });
		}
		return steps;
	}

	const visited = new Set<string>([root]);
	const items: ImpactItem[] = [];
	const queue: { id: string; hop: number; path: string[] }[] = [{ id: root, hop: 0, path: [root] }];

	while (queue.length > 0) {
		const current = queue.shift()!;
		if (current.hop >= maxHops) continue;
		for (const step of nextSteps(current.id)) {
			if (visited.has(step.id)) continue;
			const target = byId.get(step.id);
			if (!target || SKIP_KINDS.has(target.kind)) continue;
			visited.add(step.id);
			const nextPath = [...current.path, step.id];
			const hop = current.hop + 1;
			items.push({
				id: step.id,
				node: target,
				hop,
				via: step.label,
				layer: categoryOf(target.kind),
				path: nextPath
			});
			queue.push({ id: step.id, hop, path: nextPath });
		}
	}

	items.sort((a, b) => a.hop - b.hop || Number(Boolean(b.node.urgent)) - Number(Boolean(a.node.urgent)) || a.node.label.localeCompare(b.node.label));

	const grouped = new Map<string, ImpactItem[]>();
	for (const item of items) {
		const list = grouped.get(item.layer);
		if (list) list.push(item);
		else grouped.set(item.layer, [item]);
	}

	return {
		root,
		items,
		layers: [...grouped].map(([layer, list]) => ({ layer, items: list })).sort((a, b) => b.items.length - a.items.length || a.layer.localeCompare(b.layer)),
		ways: items.map((item) => item.path),
		urgentCount: items.filter((item) => item.node.urgent).length
	};
}
