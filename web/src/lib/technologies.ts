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
	const keep = (t: Technology) => {
		if (!verdict) return true;
		if (verdict === 'findings') return t.findings > 0;
		if (verdict === 'undecided') return !t.verdict || t.proposed;
		return t.verdict === verdict;
	};
	const shown = found.filter(keep);
	const options: Option[] = [
		{ value: '', label: 'All', count: found.length },
		{ value: 'findings', label: 'With findings', count: count(found, (t) => t.findings > 0) },
		{ value: 'undecided', label: 'To confirm', count: count(found, (t) => !t.verdict || t.proposed) },
		...VERDICTS.map((v) => ({ value: v, label: v[0]!.toUpperCase() + v.slice(1), count: count(found, (t) => t.verdict === v) }))
	];
	return {
		total: technologies.length,
		count: shown.length,
		options,
		areas: [...Map.groupBy(shown, (t) => t.area)].map(([name, list]) => ({ name, technologies: list }))
	};
}
