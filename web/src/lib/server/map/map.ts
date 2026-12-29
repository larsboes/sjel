import type { Decisions, Stack, Stars } from '../overview/schemas.js';
import { versionGroups } from '#lib/package-versions.js';
import { findingCount, kindLabel, matcher, severityRank, THIS_MAC } from '../overview/views.js';

/** Projects, this Mac, technologies and packages. A package with a technology note is part of that technology. */
export type Kind = 'project' | 'mac' | 'technology' | 'package';
export type MapNode = {
	/** `project:own/app`. It is also the address of the node: `/map?at=project:own/app`. */
	id: string;
	kind: Kind;
	label: string;
	/** What it is for, or what kind of package it is. */
	detail: string;
	/** The group on the overview: an area, or the folder of a project. */
	group: string;
	findings: number;
	urgent: boolean;
};
export type Relation = 'connects' | 'instead' | 'uses' | 'includes';
type Edge = { from: string; to: string; relation: Relation; inferred: boolean; version: string };

export type Neighbour = MapNode & {
	inferred: boolean;
	version: string;
	reports?: { advisory: string; version: string; severity: string }[];
};
export type Side = 'left' | 'right';
export type Group = { title: string; side: Side; nodes: Neighbour[] };
export type FocusUpdate = {
	package: string;
	current: string;
	latest: string;
	severity: string;
	route: string;
	reason: string;
};
export type FocusDecision = {
	id: string;
	title: string;
	why: string;
	urgent: boolean;
	target: string;
};
export type Focus = {
	node: MapNode;
	versions?: { version: string; count: number }[];
	verdict: string;
	proposed: boolean;
	facts: { label: string; value: string }[];
	/** What the scan found here. Empty also when the findings belong to the neighbours. */
	problems: { text: string; severity: string; urgent: boolean; at: string }[];
	/** Security updates from `decisions.json` for this node. */
	updates: FocusUpdate[];
	/** Open decisions from `decisions.json` targeting this node. */
	decisions: FocusDecision[];
	/** The page with everything about it, or an empty text. */
	page: string;
	groups: Group[];
};

type Index = { nodes: Map<string, MapNode>; edges: Edge[]; around: Map<string, Edge[]> };
type Sources = { stack: Stack | null; stars: Stars | null; decisions?: Decisions | null };

export const nodeId = (kind: Kind, name: string) => `${kind}:${name}`;
const placeId = (name: string) => nodeId(name === THIS_MAC ? 'mac' : 'project', name);
/** The folders below ~/Developer, as the owner says them. Another folder keeps its name. */
const FOLDERS: Record<string, string> = {
	own: 'My projects',
	clients: 'Client work',
	collab: 'With others',
	forks: 'Forks'
};
const folderOf = (name: string) => {
	const folder = name.includes('/') ? name.split('/')[0]! : '';
	if (!folder) return 'Other projects';
	return Object.hasOwn(FOLDERS, folder) ? FOLDERS[folder]! : folder.charAt(0).toUpperCase() + folder.slice(1);
};
const placeOf = (f: { project: string; target: string }) => f.project || f.target;
/** Include packages even when the overview folds them into a technology. */
export function reviewPackages(stars: Stars | null) {
	return (stars?.packages ?? [])
		.filter((p) => findingCount(p) > 0)
		.map((p) => ({
			id: nodeId('package', p.id), name: p.name, kind: kindLabel(p.kind),
			findings: findingCount(p), urgent: p.findings.urgent ?? 0
		}))
		.sort((a, b) => b.urgent - a.urgent || b.findings - a.findings || a.name.localeCompare(b.name));
}

function build({ stack, stars }: Sources): Index {
	const nodes = new Map<string, MapNode>();
	const edges = new Map<string, Edge>();
	const link = (from: string, to: string, relation: Relation, inferred = false, version = '') => {
		if (from === to || !nodes.has(from) || !nodes.has(to)) return;
		const key = `${relation}\n${from}\n${to}`;
		const known = edges.get(key);
		if (!known) edges.set(key, { from, to, relation, inferred, version });
		// One source that states the link is enough.
		else edges.set(key, { ...known, inferred: known.inferred && inferred, version: known.version || version });
	};
	const place = (name: string, findings = 0) => {
		const id = placeId(name);
		const known = nodes.get(id);
		if (known) known.findings = Math.max(known.findings, findings);
		else {
			const mac = name === THIS_MAC;
			nodes.set(id, {
				id,
				kind: mac ? 'mac' : 'project',
				label: mac ? name : name.slice(name.indexOf('/') + 1),
				detail: mac ? 'Installed here' : name,
				group: mac ? 'Devices' : folderOf(name),
				findings,
				urgent: false
			});
		}
		return id;
	};

	for (const t of stack?.technologies ?? []) {
		nodes.set(nodeId('technology', t.name), {
			id: nodeId('technology', t.name),
			kind: 'technology',
			label: t.name,
			detail: t.use,
			group: t.area,
			findings: t.findings.length,
			urgent: t.findings.some((f) => f.urgent)
		});
	}
	for (const t of stack?.technologies ?? []) {
		const id = nodeId('technology', t.name);
		for (const r of t.connects_to) link(id, nodeId('technology', r.name), 'connects', r.inferred);
		for (const r of t.instead_of) link(id, nodeId('technology', r.name), 'instead', r.inferred);
		for (const p of t.projects) {
			const version = p.uses.map((u) => u.versions.join(', ') || u.spec).find(Boolean) ?? '';
			const at = place(p.name, p.findings);
			link(at, id, 'uses', false, version);
			// The snapshot counts the findings of a project. Which ones are urgent, only the technology says.
			if (t.findings.some((f) => f.urgent && placeOf(f) === p.name)) nodes.get(at)!.urgent = true;
		}
		if (t.installed) link(place(THIS_MAC), id, 'uses', false, t.installed);
	}
	for (const p of stars?.packages ?? []) {
		const technology = nodeId('technology', p.technology);
		const known = Boolean(p.technology) && nodes.has(technology);
		const id = nodeId('package', p.id);
		nodes.set(id, {
			id,
			kind: 'package',
			label: p.name,
			detail: p.description || kindLabel(p.kind),
			group: kindLabel(p.kind),
			findings: findingCount(p),
			urgent: (p.findings.urgent ?? 0) > 0
		});
		if (known) link(technology, id, 'includes');
		for (const use of p.uses) {
			const at = place(use.by);
			if (known) link(at, technology, 'uses', false, use.version);
			link(at, id, 'uses', false, use.version);
		}
	}

	const around = new Map<string, Edge[]>();
	for (const edge of edges.values())
		for (const id of [edge.from, edge.to]) {
			const list = around.get(id);
			if (list) list.push(edge);
			else around.set(id, [edge]);
		}
	return { nodes, edges: [...edges.values()], around };
}

// A snapshot is replaced as a whole, so the same objects always give the same map.
let last: { sources: Sources; index: Index } | undefined;
function indexOf({ stack, stars }: Sources): Index {
	if (last?.sources.stack !== stack || last.sources.stars !== stars)
		last = { sources: { stack, stars }, index: build({ stack, stars }) };
	return last.index;
}

/** Every node and link, for a client that draws its own map. */
export const graph = (sources: Sources) => {
	const { nodes, edges } = indexOf(sources);
	return { nodes: [...nodes.values()], edges };
};

/** Problems first, then what most others use, then the name. */
const byWeight = (index: Index) => (a: MapNode, b: MapNode) =>
	Number(b.urgent) - Number(a.urgent) ||
	Math.sign(b.findings) - Math.sign(a.findings) ||
	(index.around.get(b.id)?.length ?? 0) - (index.around.get(a.id)?.length ?? 0) ||
	a.label.localeCompare(b.label);

/** `uses` counts the projects that use a technology, or the technologies of a project. */
export type OverviewNode = MapNode & {
	uses: number;
	verdict: string;
	proposed: boolean;
	updates: number;
	decisions: number;
};
export type Region = { title: string; kind: 'tools' | 'projects'; nodes: OverviewNode[] };

const projectUpdatesOf = (decisions: Decisions | null | undefined, name: string) =>
	decisions?.projects?.find((p) => p.name === name)?.updates ?? [];

const projectDecisionsOf = (decisions: Decisions | null | undefined, name: string) => {
	if (!decisions) return [];
	const short = name.includes('/') ? name.slice(name.lastIndexOf('/') + 1) : name;
	return decisions.action_items.filter(
		(item) => item.target === name || item.target === short || item.title.includes(name)
	);
};

/**
 * The overview: the technologies by area, the projects by folder. Packages are left out, because there are
 * hundreds. The number says how many there are, and each one shows up beside what uses it.
 */
export function overview(sources: Sources) {
	const index = indexOf(sources);
	const all = [...index.nodes.values()];
	const onMap = (n: MapNode) => n.kind !== 'package';
	const other = (e: Edge, id: string) => index.nodes.get(e.from === id ? e.to : e.from)!;
	const usesOf = (n: MapNode) => {
		const wanted: Kind = n.kind === 'technology' ? 'project' : 'technology';
		const ends = (index.around.get(n.id) ?? []).filter((e) => e.relation === 'uses').map((e) => other(e, n.id));
		return ends.filter((o) => o.kind === wanted).length;
	};
	const techMeta = new Map(
		(sources.stack?.technologies ?? []).map((t) => [nodeId('technology', t.name), { verdict: t.verdict, proposed: t.proposed }])
	);
	const decorate = (n: MapNode): OverviewNode => {
		const meta = techMeta.get(n.id);
		const name = n.id.slice(n.id.indexOf(':') + 1);
		const updates = n.kind === 'project' ? projectUpdatesOf(sources.decisions, name) : [];
		const decs = n.kind === 'project' ? projectDecisionsOf(sources.decisions, name) : [];
		return {
			...n,
			uses: usesOf(n),
			verdict: meta?.verdict ?? '',
			proposed: meta?.proposed ?? false,
			updates: updates.length,
			decisions: decs.length,
			urgent: n.urgent || updates.some((u) => u.severity === 'critical') || decs.some((d) => d.hard_gate)
		};
	};
	const regions = (kind: Region['kind'], keep: (n: MapNode) => boolean): Region[] =>
		[...Map.groupBy(all.filter(keep), (n) => n.group)].map(([title, nodes]) => ({
			title,
			kind,
			nodes: nodes.map(decorate).sort((a, b) => b.uses - a.uses || a.label.localeCompare(b.label))
		}));
	/** The area that the projects use most comes first. */
	const weight = (r: Region) => r.nodes.reduce((sum, n) => sum + n.uses, 0);
	const tools = regions('tools', (n) => n.kind === 'technology').sort((a, b) => weight(b) - weight(a));
	const places = [...Object.values(FOLDERS), 'Other projects'];
	const rank = (r: Region) => (places.includes(r.title) ? places.indexOf(r.title) : r.title === 'Devices' ? 99 : 50);
	const projects = regions('projects', (n) => n.kind === 'project' || n.kind === 'mac').sort((a, b) => rank(a) - rank(b));
	const count = (kind: Kind) => all.filter((n) => n.kind === kind).length;
	const allRegions = [...projects, ...tools];
	const mapNodes = allRegions.flatMap((r) => r.nodes);
	const securityDecisions = sources.decisions?.action_items.map((d) => ({
		id: d.id,
		title: d.title,
		target: d.target,
		urgent: d.hard_gate
	})) ?? [];
	const totalUpdates = (sources.decisions?.projects ?? []).reduce((sum, p) => sum + p.updates.length, 0);
	return {
		regions: allRegions,
		/** What connects to what on the drawing, for the lines of one node. */
		links: index.edges
			.filter((e) => onMap(index.nodes.get(e.from)!) && onMap(index.nodes.get(e.to)!))
			.map((e): [string, string] => [e.from, e.to]),
		counts: {
			projects: count('project'),
			technologies: count('technology'),
			packages: count('package'),
			findings: mapNodes.filter((n) => n.findings > 0).length,
			urgent: mapNodes.filter((n) => n.urgent).length,
			updates: totalUpdates,
			decisions: securityDecisions.length,
			undecided: mapNodes.filter((n) => n.kind === 'technology' && (!n.verdict || n.proposed)).length
		},
		/** Open security decisions from `decisions.json`. */
		decisions: securityDecisions,
		/** The open findings where someone can act on them: a project, or a tool. */
		problems: all
			.filter((n) => n.findings > 0 && (n.kind !== 'package' || !hasTechnology(index, n.id)))
			.map(decorate)
			.sort((a, b) => Number(b.urgent) - Number(a.urgent) || b.findings - a.findings)
	};
}

const hasTechnology = (index: Index, id: string) =>
	(index.around.get(id) ?? []).some((e) => e.relation === 'includes' && e.to === id);

export function focus(sources: Sources, id: string, version = ''): Focus | null {
	const index = indexOf(sources);
	const node = index.nodes.get(id);
	if (!node) return null;
	const edges = index.around.get(id) ?? [];
	const order = byWeight(index);
	/** The other ends of the links that `keep` accepts, once each. */
	const pick = (keep: (e: Edge, other: MapNode) => boolean): Neighbour[] => {
		const found = new Map<string, Neighbour>();
		for (const edge of edges) {
			const other = index.nodes.get(edge.from === id ? edge.to : edge.from)!;
			if (!keep(edge, other)) continue;
			const known = found.get(other.id);
			found.set(other.id, {
				...other,
				inferred: edge.inferred && (known?.inferred ?? true),
				version: known?.version || edge.version
			});
		}
		return [...found.values()].sort(order);
	};
	const group = (title: string, side: Side, keep: (e: Edge, other: MapNode) => boolean): Group => ({
		title,
		side,
		nodes: pick(keep)
	});
	const isPlace = (n: MapNode) => n.kind === 'project' || n.kind === 'mac';
	const base = { node, verdict: '', proposed: false, facts: [], problems: [], updates: [], decisions: [], page: '' };
	const shown = (groups: Group[]) => groups.filter((g) => g.nodes.length);

	if (isPlace(node)) {
		const technologies = pick((_, n) => n.kind === 'technology');
		const known = new Set(technologies.map((t) => t.id));
		// A package stands for itself only when its technology is not already there.
		const covered = (n: MapNode) =>
			(index.around.get(n.id) ?? []).some((e) => e.relation === 'includes' && known.has(e.from));
		const name = id.slice(id.indexOf(':') + 1);
		const problems = (sources.stack?.technologies ?? []).flatMap((t) =>
			t.findings.filter((f) => placeOf(f) === name).map((f) => ({ ...f, technology: t.name }))
		);
		const updates = projectUpdatesOf(sources.decisions, name)
			.map((u) => ({
				package: u.package,
				current: u.current,
				latest: u.latest,
				severity: u.severity,
				route: u.route,
				reason: u.reason
			}))
			.sort((a, b) => severityRank(a.severity) - severityRank(b.severity) || a.package.localeCompare(b.package));
		const decisions = projectDecisionsOf(sources.decisions, name).map((d) => ({
			id: d.id,
			title: d.title,
			why: d.why,
			urgent: d.hard_gate,
			target: d.target
		}));
		// Beside a project, a mark means a finding in this project and not in another one.
		const here = technologies.map((t) => {
			const found = problems.filter((f) => f.technology === t.label);
			return { ...t, findings: found.length, urgent: found.some((f) => f.urgent) };
		});
		return {
			...base,
			facts: node.kind === 'mac' ? [] : [{ label: 'Folder', value: name }],
			page:
				node.kind === 'mac'
					? `/tools/packages?project=${encodeURIComponent(THIS_MAC)}`
					: `/projects/${name.split('/').map(encodeURIComponent).join('/')}`,
			problems: problems.map((f) => ({
				text: `${f.package} ${f.version}`.trim(),
				severity: f.severity,
				urgent: f.urgent,
				at: f.technology
			})),
			updates,
			decisions,
			groups: shown([
				{ title: 'Technologies', side: 'left', nodes: here.sort(order) },
				group('Other packages', 'right', (_, n) => n.kind === 'package' && !covered(n))
			])
		};
	}
	if (node.kind === 'technology') {
		const t = sources.stack!.technologies.find((x) => x.name === node.label)!;
		return {
			...base,
			verdict: t.verdict,
			proposed: t.proposed,
			facts: [
				{ label: 'Why', value: t.because },
				{ label: 'Where', value: t.where },
				{ label: 'On this Mac', value: t.installed }
			].filter((f) => f.value),
			problems: t.findings.map((f) => ({
				text: `${f.package} ${f.version}`.trim(),
				severity: f.severity,
				urgent: f.urgent,
				at: placeOf(f)
			})),
			page: `/tools/technology/${encodeURIComponent(t.name)}`,
			groups: shown([
				group('Works with', 'left', (e) => e.relation === 'connects'),
				group('Instead of', 'left', (e) => e.relation === 'instead' && e.from === id),
				group('Replaced by', 'left', (e) => e.relation === 'instead' && e.to === id),
				group('Used in', 'right', (_, n) => isPlace(n)),
				group('Packages', 'right', (e) => e.relation === 'includes')
			])
		};
	}
	const p = sources.stars!.packages.find((x) => nodeId('package', x.id) === id)!;
	const versions = versionGroups(p.uses);
	const uses = Map.groupBy(p.uses.filter((u) => !version || u.version.trim() === version), (u) => placeId(u.by));
	// Package totals alone cannot identify the projects with findings.
	const sameName = sources.stars!.packages.filter((other) => other.name === p.name && other.technology === p.technology);
	const findings = sameName.length === 1 && p.technology
		? sources.stack?.technologies.find((t) => t.name === p.technology)?.findings.filter((f) => f.package === p.name && f.version) ?? []
		: [];
	const byPlace = Map.groupBy(findings, (f) => placeId(placeOf(f)));
	const places = pick((_, n) => isPlace(n) && uses.has(n.id)).map((place) => {
		const installed = new Set(uses.get(place.id)!.map((u) => u.version.trim()));
		const reported = (byPlace.get(place.id) ?? []).filter((f) => installed.has(f.version));
		return {
			...place,
			version: [...installed].map((v) => v || 'Version unknown').join(', '),
			findings: reported.length,
			urgent: reported.some((f) => f.urgent),
			reports: reported.map((f) => ({ advisory: f.vuln, version: f.version, severity: f.severity }))
		};
	});
	return {
		...base,
		versions: versions.map((group) => ({ version: group.version, count: group.places.length })),
		verdict: p.verdict,
		facts: [
			{ label: 'Kind', value: kindLabel(p.kind) },
			{ label: 'Repository', value: p.repository }
		].filter((f) => f.value),
		problems: Object.entries(p.findings)
			.filter(([key, n]) => key !== 'urgent' && n > 0)
			.map(([severity, n]) => ({
				text: `${n} open ${n === 1 ? 'finding' : 'findings'}`,
				severity,
				urgent: false,
				at: ''
			})),
		page: `/tools/packages?q=${encodeURIComponent(p.name)}`,
		groups: shown([
			group('Part of', 'left', (e) => e.relation === 'includes'),
			{ title: 'Reported here', side: 'right', nodes: places.filter((n) => n.findings) },
			{ title: 'Used in', side: 'right', nodes: places.filter((n) => !n.findings) }
		])
	};
}

/** The best matches first: the name starts with the text, contains it, or only the description does. */
export function search(sources: Sources, text: string, limit: number) {
	const index = indexOf(sources);
	const wanted = text.trim().toLowerCase();
	if (!wanted) return { count: 0, nodes: [] };
	const matches = matcher(wanted);
	const order = byWeight(index);
	const rank = (n: MapNode) => {
		const label = n.label.toLowerCase();
		return label === wanted ? 0 : label.startsWith(wanted) ? 1 : matches(label) ? 2 : 3;
	};
	const found = [...index.nodes.values()]
		.filter((n) => matches(n.label, n.detail, n.id))
		.map((n) => ({ n, rank: rank(n) + (n.kind === 'package' && hasTechnology(index, n.id) ? 2 : 0) }))
		.sort((a, b) => a.rank - b.rank || order(a.n, b.n));
	return { count: found.length, nodes: found.slice(0, limit).map((f) => f.n) };
}
