import type { Database } from 'bun:sqlite';
import { connections, sourceOf, type Source } from '#lib/explore/relations.js';
import type { ExploreLink, ExploreNode } from '#lib/explore/types.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { projections } from '../cache.js';
import { canEdit } from '../records/edit.js';
import { isKind, type RecordKind } from '../records/fields.js';
import { historyOf, type HistoryItem } from '../records/history.js';
import { decisions } from './changes.js';
import { life, technology } from './data.js';

export type ContextCrumb = { id: string; kind: string; label: string; href: string | null };

export type ContextEdge = {
	from: string;
	to: string;
	relation: string;
	label: string;
	source: Source;
	inferred: boolean;
	day?: string;
	targetId: string;
	targetKind: string;
	targetLabel: string;
	targetHref: string | null;
	revision: number;
	removable: boolean;
};

export type ContextSuggestion = {
	from: string;
	to: string;
	relation: string;
	label: string;
	targetId: string;
	targetKind: string;
	targetLabel: string;
	targetHref: string | null;
	revision: number;
};

export type LinkRuleOption = {
	from: string;
	to: string;
	relation: string;
	label: string;
	targetKind: string;
	forward: boolean;
};

export type LinkTarget = { id: string; kind: string; label: string };

export type RecordContext = {
	nodeId: string;
	kind: string;
	owner: 'app' | 'vault' | null;
	exploreHref: string;
	private: boolean;
	breadcrumbs: ContextCrumb[];
	edges: ContextEdge[];
	suggestions: ContextSuggestion[];
	linkOptions: LinkRuleOption[];
	targets: LinkTarget[];
	activity: HistoryItem[];
};

const PARENT_RELATIONS: Record<string, { relations: string[]; reverse: boolean }[]> = {
	task: [
		{ relations: ['project'], reverse: false },
		{ relations: ['goal'], reverse: false }
	],
	project: [{ relations: ['goal'], reverse: false }],
	place: [
		{ relations: ['city'], reverse: false },
		{ relations: ['country'], reverse: false }
	],
	gear: [
		{ relations: ['container'], reverse: false },
		{ relations: ['room'], reverse: false },
		{ relations: ['object'], reverse: false }
	],
	scan: [{ relations: ['flat'], reverse: false }],
	event: [{ relations: ['venue'], reverse: false }],
	application: [{ relations: ['goal'], reverse: false }],
	book: [{ relations: ['goal'], reverse: false }]
};

const SOURCE_ORDER: Record<Source, number> = { record: 0, confirmed: 1, inventory: 2, found: 3 };

function buildBreadcrumbs(
	startId: string,
	byId: Map<string, ExploreNode>,
	links: ExploreLink[]
): ContextCrumb[] {
	const chain: ContextCrumb[] = [];
	const seen = new Set<string>([startId]);
	let current = startId;
	for (let step = 0; step < 3; step++) {
		const node = byId.get(current);
		if (!node) break;
		const rules = PARENT_RELATIONS[node.kind];
		if (!rules) break;
		let parent: ExploreNode | undefined;
		for (const rule of rules) {
			const edge = links.find((e) =>
				rule.reverse
					? e.to === current && rule.relations.includes(e.relation)
					: e.from === current && rule.relations.includes(e.relation)
			);
			const nextId = edge ? (rule.reverse ? edge.from : edge.to) : '';
			if (nextId && !seen.has(nextId) && byId.has(nextId)) {
				parent = byId.get(nextId);
				break;
			}
		}
		if (!parent) break;
		seen.add(parent.id);
		chain.unshift({ id: parent.id, kind: parent.kind, label: parent.label, href: parent.href ?? null });
		current = parent.id;
	}
	const self = byId.get(startId);
	if (self) chain.push({ id: self.id, kind: self.kind, label: self.label, href: null });
	return chain.length > 1 ? chain : [];
}

/**
 * Computes live ontology context around one Explore node ID by reusing `life()`, `technology()`, `decisions()`, and `historyOf()`.
 * People stay hidden unless `options.includePeople` is explicitly set (e.g. on `/people/[id]`).
 */
export function recordContext(
	db: Database,
	snapshots: SnapshotStore,
	nodeId: string,
	options: { recordKind?: RecordKind | 'trip'; recordId?: string; includePeople?: boolean } = {}
): RecordContext {
	const includePeople = Boolean(options.includePeople || nodeId.startsWith('person:'));
	const lifeGraph = projections.get('neighbors:life', db, snapshots, ['films', 'notes'], String(includePeople), () =>
		life(db, snapshots, includePeople)
	);
	const needsTech =
		nodeId.startsWith('reading:') || nodeId.startsWith('project:') || nodeId.startsWith('technology:');
	const techGraph = needsTech
		? projections.get('neighbors:tech', db, snapshots, ['stack', 'stars', 'decisions', 'templates'], '', () =>
				technology(snapshots, { db })
			)
		: null;

	const nodes = techGraph ? [...lifeGraph.nodes, ...techGraph.nodes] : lifeGraph.nodes;
	const links = techGraph ? [...lifeGraph.links, ...techGraph.links] : lifeGraph.links;
	const byId = new Map<string, ExploreNode>();
	for (const n of nodes) if (!byId.has(n.id)) byId.set(n.id, n);

	const self = byId.get(nodeId);
	const nodeKind = self?.kind ?? nodeId.split(':')[0] ?? 'record';
	const edits = decisions(db, includePeople);
	const revisionKey = (from: string, to: string, relation: string) => `${from}\0${to}\0${relation}`;
	const revisions = new Map(edits.map((e) => [revisionKey(e.from, e.to, e.relation), e.revision]));

	const edgeMap = new Map<string, ContextEdge>();
	for (const edge of links) {
		if (edge.from !== nodeId && edge.to !== nodeId) continue;
		const targetId = edge.from === nodeId ? edge.to : edge.from;
		const target = byId.get(targetId);
		if (!target) continue;
		const key = `${edge.from}\0${edge.to}\0${edge.relation}`;
		if (edgeMap.has(key)) continue;
		const source = sourceOf(edge);
		edgeMap.set(key, {
			from: edge.from,
			to: edge.to,
			relation: edge.relation,
			label: edge.label,
			source,
			inferred: Boolean(edge.inferred),
			day: edge.day,
			targetId,
			targetKind: target.kind,
			targetLabel: target.label,
			targetHref: target.href ?? null,
			revision: revisions.get(key) ?? 0,
			removable: edge.source === 'Confirmed'
		});
	}
	const edges = [...edgeMap.values()].sort(
		(a, b) => SOURCE_ORDER[a.source] - SOURCE_ORDER[b.source] || a.targetLabel.localeCompare(b.targetLabel)
	);

	const suggestions: ContextSuggestion[] = [];
	const rawSuggestions = lifeGraph.suggestions ?? [];
	for (const s of rawSuggestions) {
		if (s.from !== nodeId && s.to !== nodeId) continue;
		const targetId = s.from === nodeId ? s.to : s.from;
		const target = byId.get(targetId);
		if (!target) continue;
		const key = revisionKey(s.from, s.to, s.relation);
		suggestions.push({
			from: s.from,
			to: s.to,
			relation: s.relation,
			label: s.reason,
			targetId,
			targetKind: target.kind,
			targetLabel: target.label,
			targetHref: target.href ?? null,
			revision: revisions.get(key) ?? 0
		});
	}

	const linkOptions: LinkRuleOption[] = connections
		.filter(
			(c) =>
				(c.from === nodeKind || c.to === nodeKind) &&
				(includePeople || (c.from !== 'person' && c.to !== 'person'))
		)
		.map((c) => {
			const forward = c.from === nodeKind;
			return {
				from: c.from,
				to: c.to,
				relation: c.relation,
				label: c.label,
				targetKind: forward ? c.to : c.from,
				forward
			};
		});

	const wantedKinds = new Set(linkOptions.map((o) => o.targetKind));
	const targets: LinkTarget[] = [...byId.values()]
		.filter((n) => n.id !== nodeId && wantedKinds.has(n.kind))
		.map((n) => ({ id: n.id, kind: n.kind, label: n.label }))
		.sort((a, b) => a.label.localeCompare(b.label));

	const recordKind = options.recordKind;
	const owner: 'app' | 'vault' | null =
		recordKind && recordKind !== 'trip' && isKind(recordKind) ? (canEdit(db, recordKind) ? 'app' : 'vault') : null;

	const activity =
		recordKind && options.recordId
			? historyOf(db, { kind: recordKind, id: options.recordId, limit: 12, includePeople })
			: [];

	const scope = needsTech ? 'All' : 'Life';
	const exploreHref = `/explore?scope=${scope}&at=${encodeURIComponent(nodeId)}`;

	return {
		nodeId,
		kind: nodeKind,
		owner,
		exploreHref,
		private: includePeople,
		breadcrumbs: buildBreadcrumbs(nodeId, byId, links),
		edges,
		suggestions,
		linkOptions,
		targets,
		activity
	};
}
