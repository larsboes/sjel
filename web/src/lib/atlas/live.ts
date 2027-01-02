/** How the things of the atlas are now. Pure, so that every state can be tested. The server measures: server/atlas/live.ts. */
import type { AtlasIndex } from './model.js';
import type { Entity } from './types.js';

/** The worst first. A thing with several states shows the first one that it has. */
export const STATES = {
	failed: 'Failed',
	old: 'Out of date',
	running: 'At work',
	ok: 'Fine',
	/** Nobody can say at the moment, for example because the Mac sleeps. Never shown as fine. */
	unknown: 'Not known now',
	/** Off on purpose, or nothing to do. */
	off: 'Resting'
} as const;
export type State = keyof typeof STATES;
const ORDER = Object.keys(STATES) as State[];

/** What a `live` entry in the atlas can ask for, and what follows the colon. */
export const PROBES = {
	here: 'the machine that runs this app',
	from: 'the machine that sends this snapshot',
	unit: 'a service on the node',
	node: 'a machine of the homelab',
	snapshot: 'a file from the Mac',
	job: 'a schedule on the Mac',
	daemon: 'a job on the Mac that always runs',
	agent: 'a coding agent',
	repo: 'a repository',
	backup: 'a backup'
} as const;
export type ProbeKind = keyof typeof PROBES;

export interface Fact {
	state: State;
	text: string;
	/** When it was true, in Unix milliseconds. */
	at: number | null;
}
export interface Live {
	at: number;
	/** By the id of the thing. A thing that nobody measures is not in it. */
	facts: Record<string, Fact[]>;
	/** What the machines report and no entry asks for, so the map does not show it yet. */
	unmapped: { kind: 'job' | 'unit' | 'repo'; name: string }[];
}

const worst = (states: State[]): State | undefined => ORDER.find((state) => states.includes(state));

/** The state of every thing on the map. A project, a part and an area also say how the things inside them are. */
export function statesOf(index: AtlasIndex, live: Live | null): ReadonlyMap<string, State> {
	const out = new Map<string, State>();
	if (!live) return out;
	for (const entity of index.atlas.entities) {
		const inside = [...index.inside(entity.id)].flatMap((id) => (live.facts[id] ?? []).map(({ state }) => state));
		const state = worst(inside);
		if (state && !entity.past) out.set(entity.id, state);
	}
	return out;
}

/** The measured things in one of these states, the worst first. Each with the fact that says so. */
export function inState(index: AtlasIndex, live: Live | null, wanted: State[]): { entity: Entity; fact: Fact }[] {
	return Object.entries(live?.facts ?? {})
		.flatMap(([id, facts]) => {
			const entity = index.get(id);
			const fact = facts.find(({ state }) => state === worst(facts.map((one) => one.state)));
			return entity && !entity.past && fact && wanted.includes(fact.state) ? [{ entity, fact }] : [];
		})
		.sort((a, b) => ORDER.indexOf(a.fact.state) - ORDER.indexOf(b.fact.state));
}
