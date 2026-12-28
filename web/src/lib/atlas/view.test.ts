import { describe, expect, test } from 'bun:test';
import { AtlasIndex, complete } from './model.js';
import { read } from '../server/atlas/parse.js';
import { areaColumns, countsText, href, machineColumns, offSentence, readPlace, up, view } from './view.js';

const index = new AtlasIndex(
	complete(
		read(
			`things:
  - { id: machine:mac, name: Mac, summary: s }
  - { id: machine:pc, name: PC, summary: s }
  - { id: machine:spare, name: Spare, summary: s }
  - { id: platform:cloud, name: Cloud, summary: s }
  - id: area:food
    name: Food
    summary: s
    has:
      - id: project:bakery
        name: Bakery
        summary: s
        has:
          - id: part:kitchen
            name: Kitchen
            summary: s
            has:
              - id: part:oven
                name: Oven
                summary: s
                has:
                  - { id: service:baking, name: Baking, summary: s, runs-on: machine:mac }
                  - { id: service:timer, name: Timer, summary: s, runs-on: [machine:mac, machine:pc] }
              - { id: part:sink, name: Sink, summary: s }
          - { id: part:shop, name: Shop, summary: s, runs-on: platform:cloud, uses: service:baking }
      - { id: project:stall, name: Stall, summary: s }
  - { id: project:loose, name: Loose, summary: s }
flows:
  - id: order
    title: An order
    question: q
    steps:
      - { at: part:shop, text: one }
      - { at: service:baking, text: two }
      - { at: part:shop, text: three }`,
			'town.yaml'
		)
	)
);
type Inner = 'parts' | 'running';
const rows = (place: Parameters<typeof view>[1], layer: Inner = 'parts') =>
	view(index, place)[layer]?.map((r) => [r.title, r.items.map((i) => i.name)]);

describe('address', () => {
	const back = (query: string) => href(readPlace(new URLSearchParams(query)));
	test('reads and writes the same place', () => {
		for (const q of ['', '?at=part:sjel/ios', '?off=machine:mac', '?off=machine:mac&at=part:shop', '?story=order&step=2']) {
			expect(back(q)).toBe(`/atlas${q}`);
		}
	});
	test('a story excludes the rest, a strange step is the first, and "at" the same as "off" is left out', () => {
		expect(back('?story=order&at=part:shop&step=x')).toBe('/atlas?story=order&step=1');
		expect(back('?story=order&step=-4')).toBe('/atlas?story=order&step=1');
		expect(back('?off=machine:mac&at=machine:mac')).toBe('/atlas?off=machine:mac');
	});
});

test('up: one level at a time, and out of a story or a what-if first', () => {
	expect(up({ at: 'part:oven' }, index)).toEqual({ at: 'part:kitchen' });
	expect(up({ at: 'area:food' }, index)).toEqual({});
	expect(up({ at: 'machine:mac' }, index)).toEqual({});
	expect(up({ off: 'machine:mac', at: 'part:shop' }, index)).toEqual({ off: 'machine:mac' });
	expect(up({ off: 'machine:mac' }, index)).toEqual({ at: 'machine:mac' });
	expect(up({ story: 'order', step: 3 }, index)).toEqual({});
	expect(up({}, index)).toBeNull();
});

describe('view', () => {
	test('at rest nothing is lit and the inner layers have no names', () => {
		expect(view(index, {})).toMatchObject({ mode: 'rest', strong: null, lit: null, parts: null, running: null, lost: false });
	});

	test('a part shows each level on the way to it', () => {
		expect(rows({ at: 'part:oven' })).toEqual([
			['Bakery', ['Kitchen', 'Shop']],
			['Kitchen', ['Oven', 'Sink']]
		]);
	});

	test('a project shows its parts, one without parts shows none, an area shows those of its projects', () => {
		expect(rows({ at: 'project:bakery' })).toEqual([['Bakery', ['Kitchen', 'Shop']]]);
		expect(rows({ at: 'project:stall' })).toEqual([]);
		expect(rows({ at: 'area:food' })).toEqual([['Bakery', ['Kitchen', 'Shop']]]);
	});

	test('a machine names the deepest parts that belong to what runs there', () => {
		expect(rows({ at: 'machine:mac' })).toEqual([['Bakery', ['Oven']]]);
	});

	test('running things are named by machine, only where the cut goes through', () => {
		expect(rows({ at: 'project:bakery' }, 'running')).toEqual([
			['Mac', ['Baking', 'Timer']],
			['PC', ['Timer']]
		]);
		expect(rows({ at: 'machine:pc' }, 'running')).toEqual([['PC', ['Timer']]]);
		expect(rows({ at: 'project:stall' }, 'running')).toEqual([]);
	});

	test('a what-if marks what is off, what stops, what loses something and what contains them', () => {
		const v = view(index, { off: 'machine:mac' });
		expect([...v.marks].sort()).toEqual(
			[
				['machine:mac', 'off'],
				['service:baking', 'stops'],
				['service:timer', 'loses'],
				['part:shop', 'loses'],
				['part:oven', 'around'],
				['part:kitchen', 'around'],
				['project:bakery', 'around']
			].sort() as never
		);
		expect([...v.lit!]).toEqual([...v.marks.keys()]);
		expect(v.strong!.id).toBe('machine:mac');
		expect(view(index, { off: 'machine:mac', at: 'part:shop' }).strong!.id).toBe('part:shop');
		expect(offSentence(v.off!.entity, v.off!.impact)).toBe('Mac is off: 1 thing stops, 2 things lose something.');
		expect(offSentence(index.get('machine:spare')!, index.impact('machine:spare'))).toBe('Spare is off: everything else goes on.');
	});

	test('a story numbers its steps, also twice at one thing, and stays inside its length', () => {
		const v = view(index, { story: 'order', step: 9 });
		expect(v.story!.step).toBe(3);
		expect(v.strong!.id).toBe('part:shop');
		expect(v.numbers.get('part:shop')).toEqual([1, 3]);
		expect(v.lit!.has('project:bakery')).toBe(true);
		expect(v.lit!.has('project:stall')).toBe(false);
	});

	test('an unknown address shows the rest state and says so', () => {
		for (const place of [{ at: 'part:gone' }, { off: 'part:gone' }, { story: 'gone' }]) {
			expect(view(index, place)).toMatchObject({ mode: 'rest', lost: true });
		}
	});
});

test('columns: areas with their projects and a last one for loose projects, machines that run something, and the rest', () => {
	expect(areaColumns(index).map((c) => [c.area?.name ?? null, c.projects.map((p) => p.name)])).toEqual([
		['Food', ['Bakery', 'Stall']],
		[null, ['Loose']]
	]);
	const { machines, elsewhere } = machineColumns(index);
	expect([machines.map((m) => m.name), elsewhere.map((m) => m.name)]).toEqual([['Mac', 'PC'], ['Spare', 'Cloud']]);
});

test('counts in words, and nothing when there is nothing to count', () => {
	const say = (id: string) => countsText(index, index.get(id)!);
	expect(say('project:bakery')).toBe('3 parts, 2 things running in 3 places');
	expect(say('machine:mac')).toBe('2 things run here');
	expect(say('machine:pc')).toBe('1 thing runs here');
	expect(say('project:stall')).toBe('');
});
