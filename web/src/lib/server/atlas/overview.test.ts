import { expect, test } from 'bun:test';
import { statesOf } from '#lib/atlas/live.js';
import { AtlasIndex, complete, problems } from '#lib/atlas/model.js';
import { chartOf, picture, stateOf } from '#lib/atlas/overview.js';
import { combine, read } from './parse.js';

const sample = await Bun.file(new URL('../../../../samples/atlas.yaml', import.meta.url)).text();
const atlasOf = (...texts: string[]) => combine(...texts.map((text, i) => read(text, `${i}.yaml`)));
const atlas = complete(atlasOf(sample));
const index = new AtlasIndex(atlas);
const shown = picture(index, atlas.overview!);

test('the boxes stand in their columns and hold the data that lives there', () => {
	expect(problems(atlasOf(sample))).toEqual([]);
	expect(shown.columns.map(({ title }) => title)).toEqual(['Counter Mac', 'Kitchen PC']);
	expect(shown.boxes.map(({ id, column }) => [id, column])).toEqual([
		['service:till', 'Counter Mac'], ['store:orders', 'Counter Mac'], ['store:recipes', 'Counter Mac'], ['group:night-work', 'Kitchen PC']
	]);
	const names = (i: number, list: 'holds' | 'expects') => shown.boxes[i]![list].map(({ name }) => name);
	expect([names(1, 'holds'), names(1, 'expects'), names(2, 'holds')]).toEqual([['Orders'], ['Old orders'], ['Old orders']]);
});

test('the lines follow the relations, and a move that is not finished is dashed', () => {
	expect(shown.lines).toEqual([
		{ from: 'group:night-work', to: 'store:recipes', texts: ['the time and the temperature'], moving: false },
		{ from: 'service:till', to: 'group:night-work', texts: ['asks for bread'], moving: false },
		{ from: 'service:till', to: 'store:orders', texts: ['writes to'], moving: false },
		{ from: 'store:recipes', to: 'store:orders', texts: ['Old orders, still moving'], moving: true }
	]);
	expect(chartOf(shown).links.filter(({ solid }) => !solid)).toHaveLength(1);
});

test('a relation of a part counts for the box around it, and a box shows its worst state', () => {
	const other = complete(atlasOf(`
things:
  - { id: machine:m, name: M, summary: s }
  - id: part:shop
    name: Shop
    summary: s
    has: [{ id: service:till, name: Till, summary: s, runs-on: machine:m, writes: store:box }]
  - { id: store:box, name: Box, summary: s, runs-on: machine:m }
overview:
  columns: [{ title: All, things: [part:shop, { name: Two, summary: s, of: [store:box, machine:m] }] }]
  data: []`));
	const own = new AtlasIndex(other);
	const all = picture(own, other.overview!);
	expect(all.lines).toMatchObject([{ from: 'part:shop', to: 'group:two' }]);
	const fact = (state: 'ok' | 'failed') => [{ state, text: '', at: null }];
	const states = statesOf(own, { at: 0, facts: { 'store:box': fact('ok'), 'machine:m': fact('failed') }, unmapped: [] });
	expect(all.boxes.map((box) => stateOf(box, states))).toEqual([undefined, 'failed']);
});

test('a wrong overview says what is wrong', () => {
	const wrong = (overview: string) => problems(atlasOf(sample, `overview: ${overview}`));
	expect(wrong('{ columns: [{ at: machine:mac, things: [store:gone] }], data: [] }')).toEqual(['overview: unknown entity "store:gone"']);
	expect(wrong('{ columns: [{ title: A, things: [store:orders, store:orders] }], data: [] }')).toEqual(['overview: "store:orders" is in two boxes']);
	expect(wrong('{ columns: [{ title: A, things: [store:orders] }], data: [{ name: Bread, home: store:recipes }] }')).toEqual(['overview: Bread lives in "store:recipes", which has no box']);
	expect(() => wrong('{ columns: [{ things: [] }], data: [] }')).toThrow('a column needs "title" or "at"');
	expect(() => wrong('{ columns: [], data: [{ name: Bread, home: store:orders, from: store:recipes }] }')).toThrow('Bread: "from" and "next" belong together');
	expect(() => wrong('{ columns: [], data: [], rows: [] }')).toThrow('unknown field "rows"');
});
