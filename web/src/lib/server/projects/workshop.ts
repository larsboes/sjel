/** What the snapshots of the Mac know about the repositories of one project or one client, put together. */
import { byArea, survey, templatesOf, toolsOf, type Survey, type Tool } from '#lib/explore/reach.js';
import { packagePage } from '#lib/package-versions.js';
import { findingsOf } from '../../../routes/api/projects/projects.js';
import { activityOf } from '../activity/activity.js';
import { technology } from '../explore/data.js';
import { nodeId } from '../map/map.js';
import type { Finding } from '../overview/copies.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { placePages, projectRows, repositoryPage, severityRank, type loadAll } from '../overview/views.js';
import type { Repositories } from './match.js';

type All = ReturnType<typeof loadAll>;

/** Every repository that a snapshot or the list of templates names. */
export function repositoriesIn(all: All, snapshots: SnapshotStore): Repositories {
	const list = snapshots.get('templates');
	const templates = list.state === 'ok' ? list.data.templates.flatMap(({ projects }) => projects) : [];
	const active = activityOf(snapshots).data?.repos.map(({ path }) => path) ?? [];
	return { names: [...new Set([...projectRows(all).map(({ name }) => name), ...templates, ...active])], groups: all.stars?.groups ?? {} };
}

const unique = (list: string[]) => [...new Set(list.filter(Boolean))];
/** The same tool in several repositories is one tool, with every version that they have. */
function merged(tools: Tool[]): Tool {
	return {
		node: tools[0]!.node,
		version: unique(tools.map(({ version }) => version)).join(', '),
		parts: [...new Map(tools.flatMap(({ parts }) => parts).map((part) => [`${part.label}\n${part.version}`, part])).values()],
		findings: [...new Map(tools.flatMap(({ findings }) => findings).map((finding) => [finding.id, finding])).values()]
	};
}
const nameIn = (id: string) => id.slice(id.indexOf(':') + 1);
const toolRow = ({ node, version, parts, findings }: Tool) => ({
	name: node.label,
	href: node.kind === 'package' ? packagePage(nameIn(node.id)) : `/tools/technology/${encodeURIComponent(node.label)}`,
	versions: parts.length ? parts.map((part) => `${part.label} ${part.version}`.trim()) : version ? [version] : [],
	verdict: node.kind === 'technology' ? (node.status ?? '') : '',
	findings: findings.length,
	urgent: findings.some(({ urgent }) => urgent)
});

export type FindingGroup = {
	name: string;
	/** It can be more than `items`: the scan names only the packages of a technology. */
	count: number;
	items: Finding[];
};
const worst = ({ items }: FindingGroup) => (items[0] ? (items[0].urgent ? -1 : severityRank(items[0].severity)) : Infinity);

function sharedTools(s: Survey, repositories: string[]) {
	const here = new Set(repositories.map((name) => nodeId('project', name)));
	return [...Map.groupBy(repositories.flatMap((name) => toolsOf(s, nodeId('project', name))), ({ node }) => node.id)]
		.map(([id, tools]) => {
			const users = (s.to.get(id) ?? []).filter(({ relation, from }) => relation === 'uses' && s.byId.get(from)?.kind === 'project').map(({ from }) => from);
			const { name, href, verdict } = toolRow(merged(tools));
			return { name, href, verdict, technology: tools[0]!.node.kind === 'technology', here: tools.length, others: unique(users.filter((from) => !here.has(from)).map(nameIn)).sort((a, b) => a.localeCompare(b, 'en')) };
		})
		.sort((a, b) => Number(b.technology) - Number(a.technology) || b.here - a.here || b.others.length - a.others.length || a.name.localeCompare(b.name, 'en'));
}
export type SharedTool = ReturnType<typeof sharedTools>[number];

/** Null without a repository, so a project that is no code costs nothing. */
export function workshop(all: All, snapshots: SnapshotStore, repositories: string[]) {
	if (!repositories.length) return null;
	const { nodes, links } = technology(snapshots, { every: true });
	const s = survey(nodes, links);
	const rows = new Map(projectRows(all).map((row) => [row.name, row]));
	const pages = placePages(all);
	const active = activityOf(snapshots);
	const known = findingsOf(all);
	const findings = repositories
		.map((name): FindingGroup => ({ name, count: Math.max(rows.get(name)?.findings ?? 0, known.get(name)?.length ?? 0), items: known.get(name) ?? [] }))
		.filter(({ count }) => count)
		.sort((a, b) => worst(a) - worst(b) || b.count - a.count || a.name.localeCompare(b.name, 'en'));
	const shared = sharedTools(s, repositories);
	const tools = [...Map.groupBy(repositories.flatMap((name) => toolsOf(s, nodeId('project', name))), ({ node }) => node.id).values()].map(merged);
	const names = (list: Tool[]) => list.map(({ node }) => node.label);
	return {
		/** A project that only the list of templates names has no page. */
		repositories: repositories.map((name) => ({ name, href: pages[name] ?? (active.of([name]).length ? repositoryPage(name) : ''), updates: rows.get(name)?.updates ?? 0, findings: findings.find((one) => one.name === name)?.count ?? 0 })),
		/** Null when the scan does not know the technologies of any of them. */
		found: findings.length || repositories.some((name) => rows.get(name)?.technologies) ? findings.reduce((sum, { count }) => sum + count, 0) : null,
		urgent: findings.reduce((sum, { items }) => sum + items.filter(({ urgent }) => urgent).length, 0),
		findings,
		tools: byArea(tools.sort((a, b) => a.node.label.localeCompare(b.node.label, 'en'))).map(({ title, entries }) => ({ title, tools: entries.map(toolRow) })),
		/** What at least two of them use, and what one of them has in common with a repository outside. */
		shared: shared.filter(({ here }) => here > 1),
		elsewhere: shared.filter(({ here, others }) => here === 1 && others.length),
		templates: repositories.flatMap((name) =>
			templatesOf(s, nodeId('project', name)).map(({ template, known, same, added, missing, versions }) => ({
				repository: name, name: template.label, summary: template.detail, href: `/explore?scope=technology&at=${encodeURIComponent(template.id)}`,
				known, same, added: names(added), missing: names(missing),
				versions: versions.map(({ node, project, template }) => ({ name: node.label, project, template }))
			}))
		),
		/** Old or missing data always shows. */
		ages: [all.freshness('stack'), all.freshness('stars'), all.freshness('decisions')].filter(({ state }) => state !== 'ok')
	};
}
export type Workshop = NonNullable<ReturnType<typeof workshop>>;
