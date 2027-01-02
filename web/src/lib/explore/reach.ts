/**
 * Who uses a tool, and what a project uses. A tool is a technology or a package. A template counts as a project that
 * others are made from. Everything here reads the inventory, so an answer is only as complete as its records.
 */
import { folderRank } from './folders.js';
import type { ExploreLink, ExploreNode } from './types.js';

/** The nodes and links by their ends. */
export type Survey = { byId: Map<string, ExploreNode>; from: Map<string, ExploreLink[]>; to: Map<string, ExploreLink[]> };
export function survey(nodes: ExploreNode[], links: ExploreLink[]): Survey {
	return { byId: new Map(nodes.map((n) => [n.id, n])), from: Map.groupBy(links, (l) => l.from), to: Map.groupBy(links, (l) => l.to) };
}
type Name = ExploreLink['relation'];
const out = (s: Survey, id: string, relation: Name) => (s.from.get(id) ?? []).filter((l) => l.relation === relation && s.byId.has(l.to));
const into = (s: Survey, id: string, relation: Name) => (s.to.get(id) ?? []).filter((l) => l.relation === relation && s.byId.has(l.from));

export const isTool = (kind: string) => kind === 'technology' || kind === 'package';
/** What uses tools. */
export const isUser = (kind: string) => kind === 'project' || kind === 'mac' || kind === 'template';

/** A package that belongs to a technology, with the version of one project. */
export type Part = { label: string; version: string };
/** The packages of a technology that a project has. */
const partsOf = (s: Survey, tool: string, user: string): Part[] => {
	const own = new Set(out(s, tool, 'includes').map((l) => l.to));
	return out(s, user, 'uses').filter((l) => own.has(l.to)).map((l) => ({ label: s.byId.get(l.to)!.label, version: l.version ?? '' }));
};
export type Group<T> = { title: string; entries: T[] };
const byName = (a: { node: ExploreNode }, b: { node: ExploreNode }) => a.node.label.localeCompare(b.node.label);
const inFolders = <T extends { node: ExploreNode }>(entries: T[], order: (a: T, b: T) => number = byName): Group<T>[] =>
	[...Map.groupBy(entries, (e) => e.node.group ?? '')]
		.map(([title, list]) => ({ title, entries: list.sort(order) }))
		.sort((a, b) => folderRank(a.title) - folderRank(b.title) || a.title.localeCompare(b.title));

// --- From a tool to the projects --------------------------------------------------------------------

/** How many tools can stand between. The last one is the limit of every search. */
export const BETWEEN = [0, 1, 2] as const;
export type Affected = {
	node: ExploreNode;
	/** The tools and templates between, from the one that was asked about. Empty: it uses the tool itself. */
	through: ExploreNode[];
	/** The version of the last tool on the way, which is the one that the project has. */
	version: string;
	parts: Part[];
};
export type Reach = {
	groups: Group<Affected>[];
	direct: number;
	/** Possible, because the inventory does not say whether the project depends on it. */
	possible: number;
	/** How many more one further step would find. */
	beyond: number;
	/** The IDs from the tool to each project, for the graph. */
	ways: string[][];
};

/**
 * What a change to a tool can affect, up to `limit` tools away. Each project counts once, on its shortest way.
 *
 * Only a `uses` link is certain. The other ways are possible ones:
 * - a package reaches the users of its technology, except the ones that are known to have other packages of it;
 * - a technology reaches the users of the technologies whose note says that they work with it;
 * - a template reaches the projects made from it, as far as nobody measured their own tools.
 */
export function reach(s: Survey, id: string, limit: number): Reach {
	const start = s.byId.get(id);
	const found = new Map<string, Affected>();
	const later = new Set<string>();
	// Each tool is visited once, so tools that work with each other end the search.
	const seen = new Set([id]);
	let layer: string[][] = start && isTool(start.kind) ? [[id]] : [];
	for (let between = 0; between <= limit + 1 && layer.length; between++) {
		const next: string[][] = [];
		const go = (way: string[], to: string) => {
			if (seen.has(to)) return;
			seen.add(to);
			next.push([...way, to]);
		};
		for (const way of layer) {
			const at = way.at(-1)!;
			const template = s.byId.get(at)!.kind === 'template';
			const before = s.byId.get(way.at(-2) ?? '');
			for (const link of template ? into(s, at, 'madeFrom') : into(s, at, 'uses')) {
				const user = s.byId.get(link.from)!;
				if (found.has(user.id) || later.has(user.id)) continue;
				if (template && out(s, user.id, 'uses').length) continue;
				const parts = template ? [] : partsOf(s, at, user.id);
				if (before?.kind === 'package' && parts.length) continue;
				if (between > limit) {
					later.add(user.id);
					continue;
				}
				found.set(user.id, { node: user, through: way.slice(1).map((step) => s.byId.get(step)!), version: link.version ?? '', parts });
				if (user.kind === 'template') go(way, user.id);
			}
			if (template) continue;
			for (const link of into(s, at, 'includes')) go(way, link.from);
			for (const link of into(s, at, 'connects')) go(way, link.from);
		}
		layer = next;
	}
	const all = [...found.values()];
	const direct = all.filter((a) => !a.through.length).length;
	return {
		groups: inFolders(all, (a, b) => a.through.length - b.through.length || byName(a, b)),
		direct,
		possible: all.length - direct,
		beyond: later.size,
		ways: all.map((a) => [id, ...a.through.map((t) => t.id), a.node.id])
	};
}

// --- From a project to its tools --------------------------------------------------------------------

export type Tool = {
	node: ExploreNode;
	version: string;
	parts: Part[];
	/** The open findings that the scan reports for this tool in this project. */
	findings: ExploreNode[];
};
/** A package counts for itself only when its technology is not already there. */
export function toolsOf(s: Survey, user: string): Tool[] {
	const uses = out(s, user, 'uses');
	const technologies = new Set(uses.map((l) => l.to).filter((to) => s.byId.get(to)!.kind === 'technology'));
	const here = new Set(into(s, user, 'foundIn').map((l) => l.from));
	return uses
		.filter((l) => technologies.has(l.to) || !into(s, l.to, 'includes').some((i) => technologies.has(i.from)))
		.map((l) => {
			const same = [l.to, ...out(s, l.to, 'includes').map((i) => i.to)];
			const findings = new Set(same.flatMap((to) => into(s, to, 'affects')).map((a) => a.from).filter((f) => here.has(f)));
			return { node: s.byId.get(l.to)!, version: l.version ?? '', parts: partsOf(s, l.to, user), findings: [...findings].map((f) => s.byId.get(f)!) };
		})
		.sort(byName);
}

export const PACKAGES = 'Other packages';
/** The areas with the most tools first, and the packages without a technology last. */
export const byArea = (tools: Tool[]): Group<Tool>[] =>
	[...Map.groupBy(tools, (t) => (t.node.kind === 'package' ? PACKAGES : (t.node.group ?? '')))]
		.map(([title, entries]) => ({ title, entries }))
		.sort((a, b) => Number(a.title === PACKAGES) - Number(b.title === PACKAGES) || b.entries.length - a.entries.length || a.title.localeCompare(b.title));

export type Similar = { node: ExploreNode; shared: number };
/** The other projects with the most tools of this one. Of two with the same number, the smaller project is closer. */
export function similar(s: Survey, project: string, most: number): Similar[] {
	const shared = new Map<string, number>();
	for (const { node } of toolsOf(s, project))
		for (const { from } of into(s, node.id, 'uses'))
			if (from !== project && s.byId.get(from)!.kind === 'project') shared.set(from, (shared.get(from) ?? 0) + 1);
	const size = new Map([...shared.keys()].map((id) => [id, toolsOf(s, id).length]));
	return [...shared]
		.map(([id, count]) => ({ node: s.byId.get(id)!, shared: count }))
		.sort((a, b) => b.shared - a.shared || size.get(a.node.id)! - size.get(b.node.id)! || byName(a, b))
		.slice(0, most);
}

// --- Templates --------------------------------------------------------------------------------------

export type VersionDiff = { node: ExploreNode; project: string; template: string };
export type Difference = {
	template: ExploreNode;
	project: ExploreNode;
	/** False when the inventory has no tool of the project, or none of the template. Then nothing can be compared. */
	known: boolean;
	same: number;
	/** What only the project has. */
	added: Tool[];
	/** What only the template has. */
	missing: Tool[];
	/** Shared tools where the recorded version differs from the template. */
	versions: VersionDiff[];
};
const versionSummary = (t: Tool) => (t.parts.length ? t.parts.map((p) => [p.label, p.version].filter(Boolean).join(' ')).join(', ') : t.version);
function difference(s: Survey, project: string, template: string): Difference {
	const [mine, theirs] = [toolsOf(s, project), toolsOf(s, template)];
	const byTemplate = new Map(theirs.map((t) => [t.node.id, t]));
	const [has, wanted] = [new Set(mine.map((t) => t.node.id)), new Set(theirs.map((t) => t.node.id))];
	const added = mine.filter((t) => !wanted.has(t.node.id));
	const versions: VersionDiff[] = [];
	for (const tool of mine) {
		const other = byTemplate.get(tool.node.id);
		if (!other) continue;
		const a = versionSummary(tool).trim();
		const b = versionSummary(other).trim();
		if (a && b && a !== b) versions.push({ node: tool.node, project: a, template: b });
	}
	return {
		template: s.byId.get(template)!, project: s.byId.get(project)!, known: mine.length > 0 && theirs.length > 0,
		same: mine.length - added.length, added, missing: theirs.filter((t) => !has.has(t.node.id)), versions
	};
}
/** The templates that a project was made from. */
export const templatesOf = (s: Survey, project: string): Difference[] =>
	out(s, project, 'madeFrom').map((l) => difference(s, project, l.to)).sort((a, b) => a.template.label.localeCompare(b.template.label));
/** The projects that were made from a template. */
export const madeFrom = (s: Survey, template: string): Group<Difference & { node: ExploreNode }>[] =>
	inFolders(into(s, template, 'madeFrom').map((l) => difference(s, l.from, template)).map((d) => ({ ...d, node: d.project })));
