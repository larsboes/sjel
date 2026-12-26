import { count, matcher, type Option } from './ui/filter.js';

export const VERDICTS = ['adopt', 'trial', 'assess', 'hold'];

export type Technology = {
	name: string;
	area: string;
	use: string;
	insteadOf: string[];
	verdict: string;
	proposed: boolean;
	projects: number;
	findings: number;
	urgent: boolean;
};

export function technologyList(technologies: Technology[], search: string, verdict: string) {
	const matches = matcher(search);
	const found = technologies.filter((t) => matches(t.name, t.use, ...t.insteadOf));
	const shown = found.filter((t) => !verdict || t.verdict === verdict);
	const options: Option[] = [
		{ value: '', label: 'All', count: found.length },
		...VERDICTS.map((v) => ({ value: v, label: v[0]!.toUpperCase() + v.slice(1), count: count(found, (t) => t.verdict === v) }))
	];
	return {
		total: technologies.length,
		count: shown.length,
		options,
		areas: [...Map.groupBy(shown, (t) => t.area)].map(([name, list]) => ({ name, technologies: list }))
	};
}
