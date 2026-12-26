/** Invented snapshots of any size for the map and the tools. The same sizes always give the same content. */
const WORDS = ['harbour', 'lantern', 'copper', 'meadow', 'signal', 'orchard', 'granite', 'velvet', 'tunnel', 'saffron', 'glacier', 'whistle'];
const VERDICTS = ['adopt', 'trial', 'assess', 'hold', ''];
const SEVERITIES = ['low', 'high', 'medium', 'critical'];
const KINDS = ['npm', 'pypi', 'cargo', 'brew', 'moon'];

export function invented(sizes: { projects: number; technologies: number; packages: number; repositories: number }) {
	let state = 7;
	const next = (below: number) => {
		state = (state * 1_103_515_245 + 12_345) % 2_147_483_648;
		return Math.floor((state / 2_147_483_648) * below);
	};
	const word = () => WORDS[next(WORDS.length)]!;
	const text = (words: number) => Array.from({ length: words }, word).join(' ');
	const some = <T>(count: number, make: (i: number) => T) => Array.from({ length: count }, (_, i) => make(i));
	const projects = some(sizes.projects, (i) => ['own/', 'clients/', 'forks/', 'labs/', ''][i % 5] + `${word()}-${i}`);
	const project = () => projects[next(projects.length)]!;
	const names = some(sizes.technologies, (i) => `${word()} ${i}`.replace(/^./, (c) => c.toUpperCase()));
	const packages = some(sizes.packages, (i) => {
		const kind = KINDS[i % KINDS.length]!;
		return { id: `${kind}:${word()}-${i}`, name: `${word()}-${i}`, kind, technology: next(3) ? names[next(names.length)]! : '' };
	});
	const reference = () => ({ name: names[next(names.length)]!, inferred: !next(3) });
	const stack = {
		schema_version: 1,
		generated: '2030-07-01T08:00:00Z',
		technologies: names.map((name, i) => {
			const own = packages.filter((one) => one.technology === name).map(({ id }) => id);
			const used = [...new Set(some(next(6), project))];
			return {
				name, note: `Knowledge/Technologies/${name}`, area: `Area ${i % 9}`, use: text(4), because: text(12), where: text(3), verdict: VERDICTS[i % 5]!,
				proposed: !next(4), instead_of: some(next(3), reference), connects_to: some(next(4), reference), packages: own,
				links: [`https://example.com/${i}`], installed: next(3) ? '' : `${i}.0`,
				projects: used.map((by) => ({ name: by, findings: next(3), uses: [{ id: own[0] ?? `file:${i}`, folder: '', spec: '^1.0.0', versions: next(2) ? [`1.${i}.0`] : [] }] })),
				findings: used.length && !next(4) ? some(1 + next(2), (n) => ({
					target: used[0]!, project: used[0]!, package: `part-${n}`, version: '1.0.0', severity: SEVERITIES[next(4)]!, vuln: `EXAMPLE-${i}-${n}`,
					fixed_in: '1.0.1', url: `https://example.com/EXAMPLE-${i}-${n}`, urgent: !next(4)
				})) : []
			};
		})
	};
	const stars = {
		schema_version: 1,
		generated: '2030-07-01T08:00:00Z',
		repositories: some(sizes.repositories, (i) => ({
			name: `example/${word()}-${i}`, description: text(8), language: ['Rust', 'Swift', ''][i % 3]!, topics: some(next(4), word), stars: next(5000),
			archived: !next(9), private: !next(9), starred_at: next(3) ? '2029-01-01T00:00:00Z' : '', own: !next(6), fork: next(8) ? '' : `me/${i}`,
			contributed: next(9) ? null : { merged: 1 }, uses: some(next(3), () => ({ by: project(), package: 'npm:x' })), technology: next(3) ? '' : names[next(names.length)]!,
			verdict: VERDICTS[next(5)]!, radar: next(5) ? '' : 'trial'
		})),
		packages: packages.map((one, i) => ({
			...one, description: text(6), repository: next(2) ? `example/${word()}` : '', verdict: VERDICTS[next(5)]!,
			uses: [...some(1 + next(3), () => ({ by: project(), version: `${i % 7}.1.0` })), ...(next(4) ? [] : [{ by: 'This Mac', version: '9.0.0' }])],
			findings: next(8) ? {} : { urgent: next(2), high: 1 + next(3) }
		}))
	};
	return { stack, stars };
}

/** About the size of the real files, with 2000 nodes. */
export const LARGE = { projects: 100, technologies: 200, packages: 1700, repositories: 700 };
