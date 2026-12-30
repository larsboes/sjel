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
	const stack = {
		...sampleStack,
		technologies: technologies.map((t) => ({
			...t,
			projects: [...new Set(Array.from({ length: 1 + roll(4) }, () => projects[roll(projects.length)]!))].map((project) => ({ name: project, findings: 0, uses: [] }))
		}))
	};
	const stars = {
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
	};
	// The scan names the findings of a package with a technology note, each at one place.
	const [sampleFinding] = sampleTechnology!.findings;
	const advisories = (technology: string) =>
		stars.packages.filter((p) => p.technology === technology && p.findings.high).flatMap((p) =>
			Array.from({ length: p.findings.high! }, (_, i) => ({
				...sampleFinding!, target: p.uses[0]!.by, project: p.uses[0]!.by, package: p.name, version: p.uses[0]!.version, vuln: `GHSA-${p.name}-${i + 1}`, url: '', severity: 'high', urgent: Boolean(p.findings.urgent) && !i
			}))
		);
	return { stack: { ...stack, technologies: stack.technologies.map((t) => ({ ...t, findings: advisories(t.name) })) }, stars };
}

const PLACES = ['Harbour', 'Lantern', 'Cedar', 'Signal', 'Copper', 'Willow', 'Stone', 'Tide', 'Orchard', 'Falcon', 'Mirror', 'Saffron', 'Linden', 'Quarry', 'Marble'];
const SPOTS = ['Café', 'Museum', 'Market', 'Pier', 'Garden', 'Hotel', 'Viewpoint', 'Bakery', 'Hall', 'Beach'];
const LANDS: [country: string, cities: string[], lat: number, lon: number][] = [
	['Norland', ['Fjordby', 'Skarvik', 'Isholm'], 61, 8], ['Costa Clara', ['Salinas', 'Porto Alto', 'Vela'], 38, -8],
	['Montany', ['Oberthal', 'Zirl', 'Seebach'], 47, 11], ['Kaori', ['Minato', 'Hoshi', 'Kawa'], 35, 136], ['Insula', ['Meltemi', 'Kalo'], 37, 25]
];
const THINGS = ['Jacket', 'Lens', 'Tripod', 'Bottle', 'Lamp', 'Backpack', 'Cable', 'Notebook', 'Boots', 'Speaker', 'Tent', 'Stove', 'Scarf', 'Drill'];
const COLOURS = ['Green', 'Black', 'Small', 'Blue', 'Old', 'Light', 'Red', 'Spare'];
const ROOMS = ['Study', 'Hall', 'Cellar', 'Kitchen', 'Bedroom'];
const VERBS = ['Plan', 'Fix', 'Write', 'Order', 'Compare', 'Sort', 'Test', 'Call about', 'Finish'];
const AIMS = ['Walk the high route', 'A calm flat', 'Speak a third language', 'Release the tool', 'Run ten kilometres', 'Make a short film', 'Cook for friends', 'Read one book a month', 'Learn to sail'];

/** Invented records of a life, for the graphs: places on trips, things in rooms, tasks towards goals, films and events. */
export function largeLife(count: number, projects: string[]) {
	let seed = 11;
	const roll = (below: number) => (seed = (seed * 16807) % 2147483647) % below;
	const pick = <T>(list: readonly T[]): T => list[roll(list.length)]!;
	const uuid = (kind: number, n: number) => `${String(kind).repeat(8)}-1111-4000-8000-${String(n).padStart(12, '0')}`;
	const share = (part: number) => Math.round(count * part);
	const record = (folder: string, id: string, name: string, fields: object) => ({ id, source: `Demo/${folder}/${id}.md`, name, fields, text: '', links: [] as { in: string; id: string; text: string }[] });
	const places = Array.from({ length: share(0.36) }, (_, i) => {
		const [country, cities, lat, lon] = LANDS[Math.min(roll(5), roll(6))]!;
		const at = roll(cities.length);
		return record('Places', uuid(1, i), `${PLACES[i % PLACES.length]} ${SPOTS[Math.floor(i / PLACES.length) % SPOTS.length]}${i >= 150 ? ' II' : ''}`, {
			kind: pick(['food', 'sight', 'walk', 'hotel']), country, city: cities[at], coordinates: [String(lat + at * 0.8 + roll(90) / 900), String(lon + at * 1.1 + roll(90) / 900)]
		});
	});
	const items = Array.from({ length: share(0.24) }, (_, i) => record('Items', uuid(2, i), `${COLOURS[i % COLOURS.length]} ${THINGS[(i + Math.floor(i / 8)) % THINGS.length]} ${Math.floor(i / 56) + 1}`, {
		category: pick(['clothing', 'electronics', 'outdoor', 'home']), location: ROOMS[Math.min(roll(5), roll(5))], status: 'owned', packable: 'yes', trip_types: ['all']
	}));
	const trips = Array.from({ length: share(0.035) }, (_, i) => {
		const [country, cities] = LANDS[i % LANDS.length]!;
		const near = places.filter((p) => (p.fields as { country: string }).country === country);
		const month = `${2024 + (i % 3)}-${String((i * 5) % 12 + 1).padStart(2, '0')}`;
		return {
			...record('Trips', uuid(3, i), `${cities[i % cities.length]} ${month.slice(0, 4)}`, { kind: 'trip', date_start: `${month}-03`, date_end: `${month}-05`, status: 'done' }),
			days: [3, 4, 5].map((day, n) => ({
				day: n + 1, date: `${month}-0${day}`, title: '', text: '', source: `Demo/Trips/${i}/${n}.md`, fields: {}, links: [],
				stops: near.length ? [...new Set(Array.from({ length: 2 + roll(2) }, () => pick(near).id))] : []
			}))
		};
	});
	const goals = AIMS.map((name, i) => ({ id: uuid(5, i), name, values: { area: ['travel', 'home', 'people', 'work', 'body'][i % 5] } }));
	const tasks = Array.from({ length: share(0.2) }, (_, i) => ({
		id: uuid(6, i), name: `${VERBS[i % VERBS.length]} the ${THINGS[(i * 3) % THINGS.length]!.toLowerCase()} ${Math.floor(i / 9) + 1}`,
		values: { ...(roll(3) ? { goal: pick(goals).id } : {}), ...(roll(4) ? { project: projects[Math.min(roll(projects.length), roll(projects.length))]!.split('/').at(-1) } : {}), status: roll(4) ? 'open' : 'done' }
	}));
	const events = Array.from({ length: share(0.03) }, (_, i) => ({ id: uuid(7, i), name: `${PLACES[i % 15]} night ${i + 1}`, values: { verdict: pick(['go', 'maybe', 'not']), day: `2030-03-${String((i % 27) + 1).padStart(2, '0')}` } }));
	const films = Array.from({ length: share(0.03) }, (_, i) => {
		const trip = trips[i % trips.length]!;
		const [, , lat, lon] = LANDS[i % LANDS.length]!;
		return { id: `film-${i}`, title: `${trip.name}, a film`, month: String((trip.fields as { date_start: string }).date_start).slice(0, 7), status: 'Delivered', points: [0, 1, 2].map((n) => ({ lat: lat + (n + (i % 3)) / 10, lon: lon + n / 10 })) };
	});
	return { places, items, trips, goals, tasks, events, films };
}
