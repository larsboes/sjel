/**
 * The atlas: what exists, in layers. Rules and where the content comes from: web/README.md, section "Atlas".
 */

/** Top to bottom. Each layer answers one question about the layer above it. */
export const LAYERS = [
	{ id: 'why', label: 'Why', question: 'What is it for?' },
	{ id: 'project', label: 'Projects', question: 'What do I make?' },
	{ id: 'part', label: 'Parts', question: 'What is it made of?' },
	{ id: 'run', label: 'Running', question: 'What does the work?' },
	{ id: 'machine', label: 'Machines', question: 'Where does it happen?' }
] as const;
export type Layer = (typeof LAYERS)[number]['id'];

/** The kind is the first word of an id and decides the layer. */
export const KINDS = {
	area: { label: 'Area', layer: 'why' },
	project: { label: 'Project', layer: 'project' },
	part: { label: 'Part', layer: 'part' },
	technology: { label: 'Technology', layer: 'part' },
	service: { label: 'Service', layer: 'run' },
	queue: { label: 'Queue', layer: 'run' },
	agent: { label: 'Agent', layer: 'run' },
	store: { label: 'Data', layer: 'run' },
	machine: { label: 'Machine', layer: 'machine' },
	platform: { label: 'Outside service', layer: 'machine' }
} as const satisfies Record<string, { label: string; layer: Layer }>;
export type Kind = keyof typeof KINDS;

/** How each relation reads from its start and, for the way back, from its end. */
export const RELATIONS = {
	'runs-on': { out: 'Runs on', in: 'Runs here' },
	uses: { out: 'Uses', in: 'Used by' },
	reads: { out: 'Reads', in: 'Read by' },
	writes: { out: 'Writes to', in: 'Written by' },
	'sends-to': { out: 'Sends to', in: 'Receives from' },
	guards: { out: 'Protects', in: 'Protected by' },
	'backs-up': { out: 'Backs up', in: 'Backed up by' },
} as const;
export type RelationKind = keyof typeof RELATIONS;

export interface Entity {
	/** "<kind>:<slug>", for example "project:sjel". */
	id: string;
	kind: Kind;
	layer: Layer;
	name: string;
	/** One line that a curious visitor understands. */
	summary: string;
	/** Two to four sentences: what it does, why it exists, what is interesting about it. */
	detail?: string;
	/** The entity that contains this one. A project's parent is its area. */
	parent?: string;
	/** GitHub repositories, "owner/name". */
	repos?: string[];
	/** A page that states this. */
	source?: string;
	/** Finished or halted. It stays on the map, but quietly. */
	past?: true;
	/** Address of a page of this app about it. */
	page?: string;
	/** How to measure it now: one or more of `PROBES` in live.ts, such as "unit:example-web". */
	live?: string[];
}

export interface Relation {
	from: string;
	to: string;
	kind: RelationKind;
	/** What flows or why, in a few words. */
	label?: string;
}

/** A short story that crosses layers, one entity per step. */
export interface Flow {
	id: string;
	title: string;
	question: string;
	steps: { at: string; text: string }[];
}

/** A box of the overview: one thing, or several that share a name there. */
export interface BoxPlan {
	id: string;
	/** Only a box for several things has its own name and text. */
	name?: string;
	summary?: string;
	of: string[];
}

/** A kind of data and its one home. `/atlas/overview` shows both. */
export interface DataKind {
	name: string;
	home: string;
	/** Where it is, or partly is, until it has moved. */
	from?: string;
	/** What is left before it has moved. */
	next?: string;
	/** Address of the page of this app that shows it. */
	page?: string;
	/** Tables of this app whose rows are counted. */
	tables: string[];
}

/** The one picture of everything: a few boxes in columns. The lines follow from the relations. */
export interface Overview {
	columns: { title?: string; at?: string; boxes: BoxPlan[] }[];
	data: DataKind[];
}

/** One file. An entity without a name adds to one that another file defines. */
export interface Source {
	entities: (Partial<Entity> & Pick<Entity, 'id' | 'kind' | 'layer'>)[];
	relations: Relation[];
	flows: Flow[];
	overview?: Overview;
}

export interface Atlas extends Source {
	entities: Entity[];
}
