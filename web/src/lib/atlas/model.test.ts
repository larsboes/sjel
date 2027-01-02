import { describe, expect, test } from 'bun:test';
import { AtlasIndex, complete, find, problems } from './model.js';
import { address, combine, read } from '../server/atlas/parse.js';
import type { Entity } from './types.js';

/** Two projects on two machines. The bakery's oven runs only on the PC, its shop on either machine. */
const TOWN = `
things:
  - id: area:food
    name: Food
    summary: To eat
    has:
      - id: project:bakery
        name: Bakery
        summary: Bakes
        source: town:README.md
        has:
          - id: part:oven
            name: Oven
            summary: Is hot
            source: town:oven.md
            has:
              - { id: service:baking, name: Baking, summary: Bakes at night, source: 'town:', runs-on: machine:pc }
          - id: service:shop
            name: Shop
            summary: Sells
            source: https://example.com/shop
            runs-on: [machine:pc, machine:mac]
            uses:
              service:baking: asks for bread
            writes: store:orders
  - id: area:fun
    name: Fun
    summary: To play
  - id: project:game
    in: area:fun
    name: Game
    summary: Is played
    source: town:game.md
    has:
      - { id: service:world, name: World, summary: Turns, source: 'town:w', runs-on: machine:mac, guards: service:shop }
  - { id: machine:pc, name: PC, summary: Loud, source: 'town:pc' }
  - { id: machine:mac, name: Mac, summary: Quiet, source: 'town:mac' }
  - { id: store:orders, name: Orders, summary: On paper, source: 'town:o', runs-on: machine:mac }
flows:
  - id: order
    title: An order
    question: What happens?
    steps:
      - { at: service:shop, text: Somebody asks }
      - { at: service:baking, text: It is baked }
`;
const town = read(TOWN, 'town.yaml');
const index = new AtlasIndex(complete(town));
const ids = (list: Iterable<Entity>) => [...list].map((e) => e.id);

describe('read', () => {
	test('nesting gives the parent, the id gives kind and layer, relations have labels', () => {
		expect(town.entities.find((e) => e.id === 'service:baking')).toEqual({
			id: 'service:baking',
			kind: 'service',
			layer: 'run',
			name: 'Baking',
			summary: 'Bakes at night',
			source: 'https://github.com/larsboes/town',
			parent: 'part:oven'
		});
		expect(town.relations).toContainEqual({ from: 'service:shop', to: 'service:baking', kind: 'uses', label: 'asks for bread' });
		expect(town.relations).toContainEqual({ from: 'service:shop', to: 'machine:mac', kind: 'runs-on' });
		expect(town.flows).toHaveLength(1);
	});

	test('a short source is a file in one of my repositories', () => {
		expect(address('sjel:web/README.md')).toBe('https://github.com/larsboes/sjel/blob/main/web/README.md');
		expect(address('https://example.com')).toBe('https://example.com');
	});

	test('a mistake says in which file and entry it is', () => {
		const wrong = (text: string) => () => read(text, 'x.yaml');
		expect(wrong('things: [{ id: project:a, colour: b }]')).toThrow('x.yaml: project:a: unknown field "colour"');
		expect(wrong('things: [{ id: thing:a }]')).toThrow('x.yaml: thing:a: an id is "<kind>:<name>"');
		expect(wrong('things: [{ name: a }]')).toThrow('x.yaml: an entry without an id');
		expect(wrong('things: { id: a }')).toThrow('must be a list');
		expect(wrong('entities: []')).toThrow('use "things", "flows" and "overview"');
		expect(read('', 'empty.yaml')).toEqual({ entities: [], relations: [], flows: [] });
	});
});

describe('combine', () => {
	const more = read(
		`things:
  - { id: project:game, summary: Other text, runs-on: machine:pc }
  - { id: project:secret, in: area:fun, name: Secret, summary: Hidden, uses: machine:gone }
  - { id: part:unknown, uses: machine:pc }`,
		'more.yaml'
	);
	const both = combine(town, more);

	test('a later file adds to an entry and its text wins, the rest stays', () => {
		const game = both.entities.find((e) => e.id === 'project:game')!;
		expect([game.name, game.summary, game.parent]).toEqual(['Game', 'Other text', 'area:fun']);
		expect(town.entities.find((e) => e.id === 'project:game')!.summary).toBe('Is played');
	});

	test('complete drops what cannot be shown', () => {
		const atlas = complete(both);
		expect(atlas.entities.some((e) => e.id === 'part:unknown')).toBe(false);
		expect(atlas.relations.some((r) => r.to === 'machine:gone')).toBe(false);
		expect(atlas.entities.some((e) => e.id === 'project:secret')).toBe(true);
	});
});

describe('problems', () => {
	test('a sound atlas has none', () => expect(problems(town)).toEqual([]));

	test('names every mistake with its entry', () => {
		const wrong = combine(
			read(
				`things:
  - { id: project:Upper, name: a, summary: b, source: 'x:' }
  - { id: project:lost, in: area:none, name: a, summary: b, source: 'x:' }
  - { id: project:loose, name: ${'n'.repeat(27)}, summary: ${'x'.repeat(141)}, source: 'x:' }
  - { id: part:x, in: part:y, name: a, summary: b, source: 'x:', uses: part:x }
  - { id: part:y, in: part:x, name: a, summary: b, source: 'http://x', runs-on: part:x }
  - { id: service:nowhere, name: a, summary: b, source: 'x:', uses: part:gone }
flows: [{ id: f, title: t, question: q, steps: [{ at: part:gone, text: t }] }]`,
				'wrong.yaml'
			)
		);
		expect(problems(wrong)).toEqual([
			'project:Upper: use lowercase letters, digits, ".", "/" and "-" in an id',
			'project:lost: unknown parent "area:none"',
			'project:loose: name has 27 characters, at most 26',
			'project:loose: summary has 141 characters, at most 140',
			'part:x: contains itself',
			'part:y: contains itself',
			'service:nowhere: say where it runs, with "runs-on"',
			'part:x uses part:x: points to itself',
			'part:y runs-on part:x: only a machine or an outside service can run something',
			'service:nowhere uses part:gone: unknown entity "part:gone"',
			'f: a story needs two steps',
			'f: unknown entity "part:gone"'
		]);
	});
});

describe('slice', () => {
	test('goes from the reason down to the machine and names who touches it', () => {
		expect([...index.slice('project:bakery')].sort()).toEqual(
			[
				...['area:food', 'project:bakery', 'part:oven', 'service:baking', 'service:shop', 'store:orders'],
				...['machine:pc', 'machine:mac', 'service:world', 'project:game', 'area:fun']
			].sort()
		);
	});

	test('from a machine it finds the reasons above it, not its neighbours’ neighbours', () => {
		const cut = index.slice('machine:pc');
		expect(cut.has('area:food')).toBe(true);
		expect(cut.has('service:baking')).toBe(true);
		expect(cut.has('service:world')).toBe(false);
		expect(cut.has('store:orders')).toBe(false);
	});

	test('an area does not light up what other areas do with it', () => {
		expect(index.slice('area:food').has('project:game')).toBe(false);
		expect(index.slice('area:food').has('machine:pc')).toBe(true);
	});

	test('an unknown id cuts nothing', () => expect(index.slice('project:none').size).toBe(0));
});

test('counts: a group of parts is not a part, and a place counts once', () => {
	expect(index.counts('project:bakery')).toEqual({ parts: 1, running: 2, places: 2 });
	expect(index.counts('project:game')).toEqual({ parts: 0, running: 1, places: 1 });
});

describe('impact', () => {
	test('what has no other place to run stops, what needs it loses something', () => {
		const { stops, loses, around } = index.impact('machine:pc');
		expect(ids(stops)).toEqual(['service:baking']);
		expect(ids(loses)).toEqual(['service:shop']);
		expect(ids(around)).toEqual(['project:bakery', 'part:oven']);
	});
	test('what it protects loses something, too', () => {
		expect(ids(index.impact('machine:mac').loses)).toEqual(['service:shop']);
		expect(ids(index.impact('service:world').loses)).toEqual(['service:shop']);
	});
	test('nothing happens when nothing outside needs it', () => {
		expect(index.impact('area:food')).toEqual({ stops: [], loses: [], around: [] });
	});
});

test('relations read in both directions, with the label', () => {
	expect(index.relations('service:baking').map((g) => [g.title, ids(g.items.map((i) => i.entity))])).toEqual([
		['Runs on', ['machine:pc']],
		['Used by', ['service:shop']]
	]);
	expect(index.relations('service:baking')[1]!.items[0]!.label).toBe('asks for bread');
});

test('a thing with parts has the relations that cross its border, not the ones inside', () => {
	const bakery = index.relations('project:bakery').map((g) => [g.title, g.items.map((i) => `${i.entity.id} (${i.label})`)]);
	expect(bakery).toEqual([
		['Runs on', ['machine:pc (2 of its parts)', 'machine:mac (Shop)']],
		['Writes to', ['store:orders (Shop)']],
		['Protected by', ['service:world (Shop)']]
	]);
});

test('path leads from the area to the entity, and project finds the owner', () => {
	expect(ids(index.path('service:baking'))).toEqual(['area:food', 'project:bakery', 'part:oven', 'service:baking']);
	expect(index.project('service:baking')?.id).toBe('project:bakery');
	expect(index.project('machine:pc')).toBeUndefined();
});

test('find puts the best name first and ignores case, accents and signs', () => {
	const list = complete(
		read(
			`things:
  - { id: part:a, name: Night queue, summary: Runs checks for obsidian-config }
  - { id: part:b, name: obsidian-config, summary: b }
  - { id: part:c, name: Obsidian config rules, summary: c }`,
			'list.yaml'
		)
	);
	expect(ids(find(list, 'Óbsidian Config'))).toEqual(['part:b', 'part:c', 'part:a']);
	expect(find(list, '  ')).toEqual([]);
});
