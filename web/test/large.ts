/** An invented inventory of any size, for the graphs. The same size always gives the same records. */
import { stack as sampleStack, stars as sampleStars } from './fixtures.js';

const AREAS = ['User interfaces', 'Data', 'Languages', 'Infrastructure', 'Testing', 'Media', 'Security', 'Machine learning', 'Documents'];
const FOLDERS = ['own', 'clients', 'collab', 'forks'];
const KINDS = ['npm', 'pypi', 'crates', 'brew'];
const START = ['amber', 'birch', 'cobalt', 'delta', 'ember', 'fjord', 'granite', 'harbour', 'indigo', 'juniper', 'kelp', 'lantern', 'maple', 'nectar', 'opal', 'pebble'];
const END = ['base', 'cast', 'deck', 'flow', 'forge', 'gate', 'kit', 'line', 'loom', 'mark', 'nest', 'path', 'query', 'router', 'store', 'wire'];

export function large(packages: number) {
	let seed = 7;
	const roll = (below: number) => (seed = (seed * 16807) % 2147483647) % below;
	const word = (n: number) => `${START[n % START.length]}-${END[Math.floor(n / START.length) % END.length]}${n >= 256 ? `-${Math.floor(n / 256) + 1}` : ''}`;
	const projects = Array.from({ length: Math.max(8, Math.round(packages / 30)) }, (_, i) => `${FOLDERS[i % 7 < 4 ? 0 : (i % 3) + 1]}/${word(i * 5 + 3)}`);
	const [sampleTechnology] = sampleStack.technologies;
	const [samplePackage] = sampleStars.packages;
	const name = (i: number) => word(i * 3 + 1).replace(/^./, (c) => c.toUpperCase());
	const count = Math.max(12, Math.round(packages / 14));
	const technologies = Array.from({ length: count }, (_, i) => ({
		...sampleTechnology!,
		name: name(i), note: '', has_note: false, area: AREAS[i % AREAS.length]!, use: 'An invented technology', because: '', verdict: ['adopt', 'trial', 'assess', 'hold', ''][roll(5)]!,
		instead_of: i % 9 === 0 && i ? [{ name: name(i - 1), inferred: false }] : [],
		connects_to: i % 2 ? [{ name: name(roll(count)), inferred: i % 4 === 1 }] : [],
		packages: [], links: [], findings: []
	}));
	return {
		stack: {
			...sampleStack,
			technologies: technologies.map((t) => ({
				...t,
				projects: [...new Set(Array.from({ length: 1 + roll(4) }, () => projects[roll(projects.length)]!))].map((project) => ({ name: project, findings: 0, uses: [] }))
			}))
		},
		stars: {
			...sampleStars,
			repositories: [],
			packages: Array.from({ length: packages }, (_, i) => {
				const kind = KINDS[Math.min(3, roll(7) >> 1)]!;
				const [total, urgent] = i % 41 === 0 ? [2, i % 123 === 0 ? 1 : 0] : [0, 0];
				// A few packages are in many projects, and most are in one.
				const uses = i % 50 === 0 ? 14 : i % 11 === 0 ? 5 : 1 + roll(2);
				return {
					...samplePackage!,
					id: `${kind}:${word(i)}`, name: word(i), kind, description: 'An invented package', repository: '',
					technology: i % 3 === 0 ? name(roll(count)) : '',
					uses: [...new Set(Array.from({ length: uses }, () => projects[roll(projects.length)]!))].map((by) => ({ ...samplePackage!.uses[0]!, by, version: `1.${roll(9)}.0` })),
					findings: total ? { high: total, urgent } : {}
				};
			})
		}
	};
}
