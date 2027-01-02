import { expect, test } from 'bun:test';
import { around, blend, changes, figures, inFall, known, levels, monthEnd } from './mix.js';

test('the months of a theme start after its last gap and end with its last price', () => {
	expect(known([null, null, 100, -50])).toEqual({ from: 2, to: 4 });
	expect(known([100, null, 30, 20, null])).toEqual({ from: 2, to: 4 });
	expect(known([0, 0])).toEqual({ from: 0, to: 2 });
	expect(known([null, null])).toBeNull();
	// Two themes share only the months in which both have a price.
	expect(known([null, 1, 2, 3], [null, null, 5, 6])).toEqual({ from: 2, to: 4 });
	expect(known([1, null], [null, 1])).toBeNull();
	expect(changes([null, 100, -50], { from: 1, to: 3 })).toEqual([0.01, -0.005]);
});

test('the yearly figures agree with _path of finance/themes.py', () => {
	// uv run python -c "import themes; print(themes._path([...]))" in finance/ prints these.
	const returns = [0.02, -0.05, 0.031, 0.007, -0.12, 0.04, 0.0155, 0.06, -0.011, 0.02, 0.003, 0.018, 0.025, -0.03];
	expect(figures(returns)).toEqual({ year: '1.3', swing: '15.5', worst: '-13.2' });
	expect(figures([0.01, 0.01])).toEqual({ year: '12.7', swing: '0.0', worst: '0.0' });
	expect(figures([0.01])).toBeNull();
});

test('a mix is set back to its share each month', () => {
	const world = [0.1, -0.2];
	const theme = [-0.1, 0.2];
	expect(levels(blend(world, theme, 0))).toEqual(levels(world));
	const half = levels(blend(world, theme, 50));
	expect(half).toHaveLength(3);
	for (const value of half) expect(value).toBeCloseTo(100, 9);
	expect(levels(blend(world, theme, 25))[1]).toBeCloseTo(105, 9);
});

test('in a past fall the mix is left alone from the high to the low', () => {
	expect(inFall('-30.0', '-40.0', 10)).toBe('-31.0');
	expect(inFall('-30.0', '-40.0', 0)).toBe('-30.0');
	expect(inFall('-10.0', '10.0', 50)).toBe('0.0');
	expect(inFall('-50.0', null, 10)).toBeNull();
});

test('a chart point stands at the end of its month', () => {
	const day = (after: number) => new Date(monthEnd('2007-01', after)).toISOString().slice(0, 10);
	expect([day(0), day(1), day(14)]).toEqual(['2006-12-31', '2007-01-31', '2008-02-29']);
});

test('a past fall shows with some months around it, and never outside the prices', () => {
	const fall = { from: '2020-02-19', to: '2020-03-23' };
	expect(around('2019-01', fall, { from: 0, to: 90 })).toEqual({ from: 11, to: 21 });
	expect(around('2019-01', fall, { from: 13, to: 16 })).toEqual({ from: 13, to: 16 });
	expect(around('2019-01', fall, { from: 15, to: 90 })).toBeNull();
	expect(around('2019-01', fall, { from: 0, to: 13 })).toBeNull();
});
