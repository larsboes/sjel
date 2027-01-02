import type { Database } from 'bun:sqlite';
import { join } from '#lib/explore/ontology.js';
import { sourceOf } from '#lib/explore/relations.js';
import { bridge } from '../explore/bridge.js';
import { life, technology } from '../explore/data.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { model } from '../records/model.js';

export type LinkStatus = 'connected' | 'inferred' | 'gap';

export type KindPair = {
	from: string;
	to: string;
	live: number;
	/** Found by a name or a date, and not confirmed. */
	inferred: number;
	/** What the model allows between the two. */
	relations: { relation: string; label: string; source: 'record' | 'found' | 'inventory' | 'confirmed'; live: number }[];
	status: LinkStatus;
};

export type Bridge = {
	from: string;
	to: string;
	/** The kind that has links to both. */
	via: string;
	/** The smaller number of the two links. */
	strength: number;
};

export type KindLinks = {
	kinds: { id: string; title: string; group: string; count: number }[];
	cells: KindPair[];
	/** Kinds without a relation of their own that meet through a third one. */
	bridges: Bridge[];
	stats: { activeLinks: number; connectedPairs: number; gaps: number; inferredOnly: number; orphanKinds: number };
};

/** Nothing about people leaves the server here, not even a number. */
const EXCLUDED = new Set(['person', 'circle']);

/** How many links each pair of kinds has now, which relations of the model have none, and which kinds meet only through a third one. */
export function kindLinks(db: Database, snapshots: SnapshotStore): KindLinks {
	const schema = model();
	const lifeData = life(db, snapshots, false);
	const techData = technology(snapshots, { db });
	const both = bridge(lifeData, techData, snapshots, db);
	const graph = join(lifeData, techData, both, 'All');

	const kindOf = new Map(graph.nodes.map((n) => [n.id, n.kind]));
	const nodeCounts = new Map<string, number>();
	for (const node of graph.nodes) {
		if (EXCLUDED.has(node.kind)) continue;
		nodeCounts.set(node.kind, (nodeCounts.get(node.kind) ?? 0) + 1);
	}

	const kinds = schema.kinds
		.filter((k) => !EXCLUDED.has(k.id))
		.map((k) => ({ id: k.id, title: k.title, group: k.group, count: nodeCounts.get(k.id) ?? 0 }));
	const allowed = new Set(kinds.map((k) => k.id));

	const pairKey = (a: string, b: string) => `${a}\0${b}`;
	const relCount = new Map<string, number>();
	const pairLive = new Map<string, { live: number; inferred: number }>();
	const touched = new Set<string>();

	for (const edge of graph.links) {
		const from = kindOf.get(edge.from);
		const to = kindOf.get(edge.to);
		if (!from || !to || !allowed.has(from) || !allowed.has(to)) continue;
		touched.add(from);
		touched.add(to);
		const rKey = `${from}\0${to}\0${edge.relation}`;
		relCount.set(rKey, (relCount.get(rKey) ?? 0) + 1);
		const pKey = pairKey(from, to);
		const prev = pairLive.get(pKey) ?? { live: 0, inferred: 0 };
		prev.live += 1;
		if (sourceOf(edge) === 'found') prev.inferred += 1;
		pairLive.set(pKey, prev);
	}

	const declared = new Map<string, KindPair['relations']>();
	const directPairs = new Set<string>();
	for (const link of schema.links) {
		for (const from of link.from) {
			for (const to of link.to) {
				if (!allowed.has(from) || !allowed.has(to)) continue;
				const key = pairKey(from, to);
				directPairs.add(key);
				directPairs.add(pairKey(to, from));
				const list = declared.get(key) ?? [];
				list.push({
					relation: link.relation,
					label: link.label,
					source: link.source,
					live: relCount.get(`${from}\0${to}\0${link.relation}`) ?? 0
				});
				declared.set(key, list);
			}
		}
	}

	const allKeys = new Set([...declared.keys(), ...pairLive.keys()]);
	const cells: KindPair[] = [];
	for (const key of allKeys) {
		const [from, to] = key.split('\0') as [string, string];
		const counts = pairLive.get(key) ?? { live: 0, inferred: 0 };
		const relations = declared.get(key) ?? [];
		const status: LinkStatus =
			counts.live === 0 ? 'gap' : counts.inferred === counts.live ? 'inferred' : 'connected';
		cells.push({ from, to, live: counts.live, inferred: counts.inferred, relations, status });
	}
	cells.sort((a, b) => b.live - a.live || a.from.localeCompare(b.from) || a.to.localeCompare(b.to));

	// Both directions count, because a shared goal joins two kinds whichever way the links point.
	const adj = new Map<string, Map<string, number>>();
	for (const cell of cells) {
		if (cell.live === 0 || cell.from === cell.to) continue;
		const addEdge = (a: string, b: string, n: number) => {
			const m = adj.get(a) ?? new Map<string, number>();
			m.set(b, (m.get(b) ?? 0) + n);
			adj.set(a, m);
		};
		addEdge(cell.from, cell.to, cell.live);
		addEdge(cell.to, cell.from, cell.live);
	}

	const best = new Map<string, Bridge>();
	for (const [via, neighbors] of adj) {
		const list = [...neighbors.entries()];
		for (let i = 0; i < list.length; i++) {
			for (let j = i + 1; j < list.length; j++) {
				const [a, countA] = list[i]!;
				const [b, countB] = list[j]!;
				if (directPairs.has(pairKey(a, b))) continue;
				const [from, to] = a < b ? [a, b] : [b, a];
				const key = pairKey(from, to);
				const strength = Math.min(countA, countB);
				const current = best.get(key);
				if (!current || strength > current.strength) {
					best.set(key, { from, to, via, strength });
				}
			}
		}
	}
	const bridges = [...best.values()].sort((a, b) => b.strength - a.strength || a.from.localeCompare(b.from)).slice(0, 12);

	return {
		kinds,
		cells,
		bridges,
		stats: {
			activeLinks: cells.reduce((sum, c) => sum + c.live, 0),
			connectedPairs: cells.filter((c) => c.status === 'connected').length,
			gaps: cells.filter((c) => c.status === 'gap').length,
			inferredOnly: cells.filter((c) => c.status === 'inferred').length,
			orphanKinds: kinds.filter((k) => k.count > 0 && !touched.has(k.id)).length
		}
	};
}
