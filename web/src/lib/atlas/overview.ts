/** The one picture: a few boxes in columns, the lines between them and the home of each kind of data. Pure. */
import type { Chart } from './data.js';
import { STATES, type State } from './live.js';
import type { AtlasIndex } from './model.js';
import { RELATIONS, type DataKind, type Entity, type Overview } from './types.js';

export interface Box {
	id: string;
	name: string;
	summary: string;
	/** The title of its column. */
	column: string;
	things: Entity[];
	/** The data that is here now, also when it still has to move away. */
	holds: DataKind[];
	/** The data that will move here. */
	expects: DataKind[];
}
export interface Line {
	from: string;
	to: string;
	/** What goes along it, in a few words each. */
	texts: string[];
	/** A move of data that is not finished. */
	moving: boolean;
}
export interface Picture {
	columns: { title: string; machine: Entity | null }[];
	boxes: Box[];
	lines: Line[];
}

/** `runs-on` is the column, and a guard is no flow. */
const FLOWS = new Set(['uses', 'reads', 'writes', 'sends-to', 'backs-up']);

export function picture(index: AtlasIndex, { columns, data }: Overview): Picture {
	const heads = columns.map(({ title, at }) => ({ title: title ?? index.get(at)!.name, machine: index.get(at) ?? null }));
	const boxes = columns.flatMap((column, i) =>
		column.boxes.map((plan): Box => {
			const things = plan.of.map((id) => index.get(id)!);
			return {
				id: plan.id,
				name: plan.name ?? things[0]!.name,
				summary: plan.summary ?? things[0]!.summary,
				column: heads[i]!.title,
				things,
				holds: data.filter(({ home, from }) => plan.of.includes(from ?? home)),
				expects: data.filter(({ home, from }) => from && plan.of.includes(home))
			};
		})
	);
	const boxOf = new Map(boxes.flatMap((box) => box.things.map((thing) => [thing.id, box.id] as const)));
	/** The box of a thing, or of the nearest thing around it that has one. */
	const owner = (id: string) => index.path(id).reverse().map((e) => boxOf.get(e.id)).find(Boolean);

	const lines = new Map<string, Line>();
	const add = (from: string | undefined, to: string | undefined, text: string, moving: boolean) => {
		if (!from || !to || from === to) return;
		const key = `${from} ${to} ${moving}`;
		const line = lines.get(key) ?? { from, to, texts: [], moving };
		if (!line.texts.includes(text)) line.texts.push(text);
		lines.set(key, line);
	};
	for (const r of index.atlas.relations)
		if (FLOWS.has(r.kind)) add(owner(r.from), owner(r.to), r.label ?? RELATIONS[r.kind].out.toLowerCase(), false);
	for (const kind of data) if (kind.from) add(boxOf.get(kind.from), boxOf.get(kind.home), `${kind.name}, still moving`, true);
	return { columns: heads, boxes, lines: [...lines.values()] };
}

export const chartOf = ({ columns, boxes, lines }: Picture): Chart => ({
	groups: columns.map(({ title }) => title),
	boxes: boxes.map(({ id, name, column }) => ({ id, title: name, group: column })),
	links: lines.map(({ from, to, moving }) => ({ from, to, solid: !moving }))
});

/** The worst state of the things in a box. */
export function stateOf(box: Box, states: ReadonlyMap<string, State>): State | undefined {
	const own = new Set(box.things.map(({ id }) => states.get(id)));
	return (Object.keys(STATES) as State[]).find((state) => own.has(state));
}
