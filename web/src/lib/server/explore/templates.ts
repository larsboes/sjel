import { folderOf } from '#lib/explore/folders.js';
import { relations } from '#lib/explore/relations.js';
import type { ExploreLink, ExploreNode } from '#lib/explore/types.js';
import { nodeId } from '../map/map.js';
import type { Templates } from '../overview/schemas.js';

type Part = { nodes: ExploreNode[]; links: ExploreLink[] };
/**
 * The templates as records beside the inventory: what each one uses and which projects come from it.
 * The list names a project that the inventory does not have, such as one without packages. It is still a project.
 */
export function templateRecords({ templates }: Templates, inventory: Part, groups: Record<string, string> = {}): Part {
	const known = new Map(inventory.nodes.map((n) => [n.id, n]));
	const nodes: ExploreNode[] = [];
	const links: ExploreLink[] = [];
	const uses = Map.groupBy(inventory.links.filter((l) => l.relation === 'uses'), (l) => l.from);
	const link = (from: string, to: string, relation: 'uses' | 'madeFrom' | 'keptIn', version?: string) => {
		if (!links.some((l) => l.from === from && l.to === to && l.relation === relation))
			links.push({ from, to, relation, label: [relations[relation].label, version].filter(Boolean).join(' · '), version, source: 'Template list' });
	};
	for (const { name, summary, source, uses: tools, projects } of templates) {
		const id = 'template:' + name;
		const unknown: string[] = [];
		const held = known.get(nodeId('project', source));
		nodes.push({ id, kind: 'template', label: name, detail: summary, group: 'Templates', href: held?.href, unknown });
		if (held) {
			link(id, held.id, 'keptIn');
			for (const { to, version } of uses.get(held.id) ?? []) link(id, to, 'uses', version);
		} else if (source) unknown.push(source);
		for (const tool of tools) {
			const to = [nodeId('technology', tool), nodeId('package', tool)].find((one) => known.has(one));
			if (to) link(id, to, 'uses');
			else unknown.push(tool);
		}
		for (const project of projects) {
			const from = nodeId('project', project);
			if (!known.has(from)) {
				const added = { id: from, kind: 'project', label: project.slice(project.indexOf('/') + 1), detail: 'Not in the inventory', group: folderOf(project, groups) };
				known.set(from, added);
				nodes.push(added);
			}
			link(from, id, 'madeFrom');
		}
	}
	return { nodes, links };
}
