/** The links that the owner adds and removes in Explore. `explore_changes` keeps them. */
export const connections = [
	{ from: 'reading', to: 'technology', relation: 'about', label: 'Related tool' },
	{ from: 'reading', to: 'package', relation: 'about', label: 'Related package' },
	{ from: 'task', to: 'film', relation: 'delivery', label: 'Film deadline' },
	{ from: 'trip', to: 'person', relation: 'companion', label: 'Travelled with' },
	{ from: 'person', to: 'place', relation: 'meeting', label: 'Met here' },
	{ from: 'person', to: 'person', relation: 'introduced', label: 'Introduced by' },
	{ from: 'film', to: 'trip', relation: 'film', label: 'Film of trip' },
	{ from: 'film', to: 'place', relation: 'film', label: 'Filmed here' },
	{ from: 'trip', to: 'place', relation: 'savedPlace', label: 'Saved for trip' },
	{ from: 'trip', to: 'place', relation: 'visit', label: 'Visited' },
	{ from: 'event', to: 'place', relation: 'venue', label: 'Held at' },
	{ from: 'event', to: 'trip', relation: 'considered', label: 'Considered for trip' },
	{ from: 'room', to: 'scan', relation: 'scan', label: 'Room in scan' }
] as const;

/** `record`: a field, a plan or a list says it. `found`: the app worked it out. `inventory`: a snapshot of the Mac says it. */
type Rule = { label: string; from: readonly string[]; to: readonly string[]; source: 'record' | 'found' | 'inventory'; fields?: readonly string[] };
/** Every other link that Explore draws. `fields` names the fields of the records that hold it. */
export const relations = {
	stop: { label: 'Stop', from: ['trip'], to: ['place'], source: 'record' },
	alternative: { label: 'Alternative', from: ['trip'], to: ['place'], source: 'record' },
	saved: { label: 'Saved for trip', from: ['trip'], to: ['place'], source: 'record' },
	packing: { label: 'Packing list', from: ['trip'], to: ['gear'], source: 'record' },
	pieces: { label: 'Includes item', from: ['outfit'], to: ['gear'], source: 'record', fields: ['outfits.pieces'] },
	goal: { label: 'Step towards', from: ['task', 'project', 'application', 'book'], to: ['goal'], source: 'record', fields: ['tasks.goal', 'projects.goal', 'applications.goal', 'books.goal'] },
	funding: { label: 'Has a funding target', from: ['goal'], to: ['funding'], source: 'record', fields: ['goals.target_eur', 'goals.status'] },
	project: { label: 'Part of', from: ['task'], to: ['project'], source: 'record', fields: ['tasks.project'] },
	pin: { label: 'On board', from: ['goal'], to: ['pin'], source: 'record', fields: ['goals.cover', 'goals.pins'] },
	reference: {
		label: 'Referenced', from: ['trip', 'place', 'person', 'gear', 'goal'],
		to: ['trip', 'place', 'person', 'gear', 'task', 'goal', 'pin', 'event', 'scan', 'project', 'funding'], source: 'record', fields: ['goals.links']
	},
	circle: { label: 'Shared circle', from: ['person'], to: ['circle'], source: 'found', fields: ['people.company', 'people.interests', 'people.skills'] },
	city: { label: 'In city', from: ['place'], to: ['city'], source: 'record', fields: ['places.city'] },
	country: { label: 'In country', from: ['place', 'city'], to: ['country'], source: 'record', fields: ['places.country'] },
	room: { label: 'Stored in', from: ['gear'], to: ['room'], source: 'record', fields: ['items.location'] },
	container: { label: 'Inside', from: ['gear'], to: ['gear'], source: 'record', fields: ['items.container'] },
	object: { label: 'Measured in', from: ['gear'], to: ['scan'], source: 'record', fields: ['items.scan_object'] },
	flat: { label: 'Scan of', from: ['scan'], to: ['flat'], source: 'record' },
	destination: { label: 'Named destination', from: ['trip', 'film'], to: ['destination'], source: 'found' },
	mentions: { label: 'Place mentioned', from: ['trip', 'film'], to: ['place'], source: 'found' },
	footage: { label: 'Footage near', from: ['film'], to: ['footage'], source: 'found' },
	mapArea: { label: 'Shown on map', from: ['film'], to: ['footage'], source: 'found' },
	nearCity: { label: 'Near city centre', from: ['city', 'footage'], to: ['destination'], source: 'found' },
	near: { label: 'Near area centre', from: ['footage'], to: ['place'], source: 'found' },
	uses: { label: 'Uses', from: ['project', 'mac', 'template'], to: ['technology', 'package'], source: 'inventory' },
	madeFrom: { label: 'Made from', from: ['project'], to: ['template'], source: 'inventory' },
	keptIn: { label: 'Kept in', from: ['template'], to: ['project'], source: 'inventory' },
	connects: { label: 'Works with', from: ['technology'], to: ['technology'], source: 'inventory' },
	instead: { label: 'Instead of', from: ['technology'], to: ['technology'], source: 'inventory' },
	includes: { label: 'Includes', from: ['technology'], to: ['package'], source: 'inventory' },
	affects: { label: 'Affects', from: ['finding'], to: ['package', 'technology'], source: 'inventory' },
	foundIn: { label: 'Found in', from: ['finding'], to: ['project', 'mac'], source: 'inventory' }
} satisfies Record<string, Rule>;
/** Explore can draw no link without a rule here, so /atlas/data and `GET /api/model` know all of them. */
export type Relation = keyof typeof relations | (typeof connections)[number]['relation'];

/** The four ways to know a link, in the order of the filter. */
export const SOURCES = ['record', 'found', 'inventory', 'confirmed'] as const;
export type Source = (typeof SOURCES)[number];
export const sourceOf = ({ relation, inferred }: { relation: Relation; inferred?: boolean }): Source =>
	inferred ? 'found' : Object.hasOwn(relations, relation) ? relations[relation as keyof typeof relations].source : 'confirmed';

/** The reason, the day and the source of a link, as the details and the graph write it. */
export const reason = (e: { label: string; day?: string; inferred?: boolean; source?: string }): string =>
	[e.label, e.day, e.inferred ? 'Suggested' : e.source === 'Record' ? '' : e.source].filter(Boolean).join(' · ');

export const other = (edge: { from: string; to: string }, id: string) => (edge.from === id ? edge.to : edge.from);
