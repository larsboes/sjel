import { join } from 'node:path';

/** Synthetic snapshots. The decisions come from the fixture that security/ checks its own writer against. */
export const decisions = await Bun.file(
	join(import.meta.dir, '../../security/fixtures/decisions-v2.json')
).json();

const finding = {
	target: 'own/auto',
	project: 'own/auto',
	package: 'alpha',
	version: '1.0.0',
	severity: 'high',
	vuln: 'GHSA-alpha',
	fixed_in: '1.0.1',
	url: 'https://example.com/GHSA-alpha',
	urgent: true
};

export const stack = {
	schema_version: 1,
	generated: '2026-01-02T12:00:00',
	scanned: '2026-01-01T00:00:00',
	technologies: [
		{
			name: 'Alpha/UI',
			note: 'Knowledge/Technologies/Alpha',
			has_note: true,
			area: 'User interfaces',
			use: 'Build pages',
			because: 'It is small',
			where: '',
			verdict: 'adopt',
			proposed: false,
			instead_of: [{ name: 'Beta', inferred: false }],
			connects_to: [{ name: 'Gamma', inferred: true }],
			packages: ['npm:alpha'],
			links: ['https://example.com/alpha', 'javascript:alert(1)'],
			installed: '',
			projects: [
				{
					name: 'own/auto',
					findings: 1,
					uses: [
						{ id: 'npm:alpha', folder: '', spec: '^1.0.0', versions: ['1.0.0'] },
						{ id: 'npm:alpha', folder: 'app', spec: '^1.0.0', versions: ['1.0.0'] }
					]
				}
			],
			findings: [finding, { ...finding, vuln: 'GHSA-scheme', url: 'javascript:alert(1)' }]
		},
		{
			name: 'Beta',
			note: 'Knowledge/Technologies/Technologies',
			has_note: false,
			area: 'Data',
			use: 'Store rows',
			because: '',
			where: '',
			verdict: '',
			proposed: false,
			instead_of: [],
			connects_to: [],
			packages: [],
			links: [],
			installed: '2.0',
			projects: [],
			findings: []
		}
	],
	no_note: [],
	problems: []
};

const repository = {
	name: 'example/alpha',
	description: 'Pages without a framework',
	language: 'TypeScript',
	topics: ['ui'],
	license: 'MIT',
	stars: 10,
	pushed: '2026-01-01T00:00:00Z',
	archived: false,
	private: false,
	starred_at: '2025-01-01T00:00:00Z',
	own: false,
	fork: '',
	contributed: null,
	uses: [{ by: 'own/auto', package: 'npm:alpha' }],
	technology: 'Alpha/UI',
	verdict: 'adopt',
	radar: ''
};

export const stars = {
	schema_version: 1,
	generated: '2026-01-02T12:00:00+01:00',
	repositories: [
		repository,
		{
			...repository,
			name: 'example/beta',
			description: 'Better than alpha',
			language: 'Rust',
			topics: ['database'],
			stars: 500,
			contributed: { merged: 1, open: 0, closed: 0 },
			uses: [],
			technology: '',
			verdict: ''
		}
	],
	packages: [
		{
			id: 'npm:alpha',
			name: 'alpha',
			kind: 'npm',
			description: 'Pages',
			repository: 'example/alpha',
			uses: [
				{ by: 'own/auto', version: '1.0.0' },
				{ by: 'This Mac', version: '1.1.0' }
			],
			technology: 'Alpha/UI',
			verdict: 'adopt',
			findings: { urgent: 1, high: 2 }
		},
		{
			id: 'brew:delta',
			name: 'delta',
			kind: 'brew',
			description: 'A command',
			repository: '',
			uses: [{ by: 'This Mac', version: '3' }],
			technology: '',
			verdict: '',
			findings: {}
		}
	]
};

const record = (id: string) => ({
	id,
	source: `Notes/${id}.md`,
	name: `Name of ${id}`,
	fields: { tags: ['a', 'b'], rating: 4, nested: { empty: null } },
	text: `Text of ${id}`,
	links: [{ in: 'text', text: '[[Name]]', id: 'place-1' }]
});

export const bundle = () => ({
	schema_version: 1,
	generated: '2026-01-02T12:00:00+01:00',
	items: [record('item-1'), record('item-2')],
	places: [record('place-1'), record('place-2')],
	people: [record('person-1')],
	trips: [
		{
			...record('trip-1'),
			days: [
				{
					day: 1,
					date: '2026-05-01',
					title: 'Arrival',
					text: '',
					stops: ['place-2', 'place-1'],
					source: 'Notes/Day 1.md',
					fields: { day: 1 },
					links: [{ in: 'text', text: '[[Old name]]', problem: 'unresolved' }]
				},
				{
					day: 2,
					date: null,
					title: null,
					text: 'Free',
					stops: ['place-2'],
					source: 'Notes/Day 2.md',
					fields: { day: 2 },
					links: []
				}
			]
		}
	]
});

/** A room of 4 by 3 m with a door at the lower wall. The transforms are columns, as RoomPlan writes them. */
export function scan() {
	const at = (x: number, z: number, degrees = 0): number[] => {
		const [c, s] = [Math.cos((degrees * Math.PI) / 180), Math.sin((degrees * Math.PI) / 180)];
		return [c, 0, s, 0, 0, 1, 0, 0, -s, 0, c, 0, x, 1.2, z, 1];
	};
	const part = (dimensions: number[], transform: number[]) => ({ dimensions, transform, confidence: { high: {} } });
	return {
		schema_version: 1,
		flat: 'Demo flat',
		stamp: '2026-01-31_1830',
		objects: {
			units: 'meters',
			objects: [
				{ id: 'sofa-1', category: 'sofa', confidence: 'high', dimensions_m: [2, 0.8, 0.9], source_id: 'S-1' },
				{ id: 'table-1', category: 'table', confidence: 'medium', dimensions_m: [1.2, 0.74, 0.7], source_id: 'S-2' },
				{ id: 'chair-1', category: 'officeChair', confidence: 'low', dimensions_m: [0.5, 0.9, 0.5] }
			] as { id: string; category: string; confidence: string; dimensions_m: number[]; source_id?: string }[]
		},
		plan: {
			walls: [
				part([4, 2.5, 0], at(2, 0)),
				part([3, 2.5, 0], at(4, 1.5, 90)),
				part([4, 2.5, 0], at(2, 3)),
				part([3, 2.5, 0], at(0, 1.5, 90))
			],
			doors: [part([0.9, 2, 0], at(3, 3))],
			windows: [part([1.4, 1.2, 0], at(2, 0))],
			objects: [
				{ identifier: 'S-1', ...part([2, 0.8, 0.9], at(2, 0.5)) },
				{ identifier: 'S-2', ...part([1.2, 0.74, 0.7], at(0.6, 2, 90)) }
			]
		}
	};
}
