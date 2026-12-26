import { matcher, options } from './ui/filter.js';

export type Project = { name: string; technologies: number; packages: number; findings: number; updates: number };
const FILTERS: Record<string, [string, (p: Project) => boolean]> = {
	'': ['All', () => true],
	updates: ['With updates', (p) => p.updates > 0],
	findings: ['With findings', (p) => p.findings > 0]
};

/** The projects by folder. The folder below ~/Developer sets the owner. A project beside these folders is its own group. */
export function projectList(projects: Project[], search: string, filter: string) {
	const matches = matcher(search);
	const matching = projects.filter((p) => matches(p.name));
	const shown = matching.filter((FILTERS[filter] ?? FILTERS['']!)[1]).sort((a, b) => a.name.localeCompare(b.name, 'en'));
	const groups = Map.groupBy(shown, ({ name }) => (name.includes('/') ? name.split('/')[0]! : ''));
	return {
		total: projects.length,
		count: shown.length,
		options: options(FILTERS, matching),
		groups: [...groups].map(([name, list]) => ({ name, projects: list }))
	};
}
