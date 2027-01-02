import { expect, test } from 'bun:test';
import { change, falls, instead } from './percent.js';

test('a fall has a true minus, and a missing figure is a dash', () => {
	expect(change('-12.3')).toBe('−12.3%');
	expect(change('4.0')).toBe('4%');
	expect(change(null)).toBe('–');
});

test('a theme that did not exist yet does not count as calm', () => {
	expect(falls([null, '-30.0', '-5.0'], ['-50.0', '-20.0', '-15.0'])).toEqual({ of: 2, deeper: 1, worst: { own: -30, world: -20, i: 1 } });
	expect(falls([null], ['-50.0'])).toEqual({ of: 0, deeper: 0, worst: undefined });
});

test('a changed figure names the one before, and an equal one does not repeat it', () => {
	expect(instead('-22.1', '-25.0')).toBe('−22.1% instead of −25%');
	expect(instead('-25.0', '-25.0')).toBe('still −25%');
});
