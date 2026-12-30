import { expect, test } from 'bun:test';
import { needsOf } from './needs.js';

const decision = (id: string, urgent = false) => ({ id, target: id, title: id, why: '', command: '', urgent, answers: [], evidence: '' });
const fix = (name: string, severity: string) => ({ package: name, current: '1', latest: '2', severity, reason: '', projects: [] });
const order = (...input: Parameters<typeof needsOf>) => needsOf(...input).map(({ id }) => id);

test('the most serious comes first, whichever source it has', () => {
	const found = { items: [decision('review'), decision('leak', true)], fixes: [fix('a', 'critical'), fix('b', 'high'), fix('c', 'low'), fix('d', '')] };
	expect(order(found)).toEqual(['leak', 'a@2', 'b@2', 'review', 'c@2', 'd@2']);
});

test('a failed nightly run stays visible even without the scan, a pass stays with the machines', () => {
	const age = { name: 'nightly', label: 'Nightly checks', state: 'old', at: 1, age: '2 days ago', time: '' } as const;
	expect(order(null, { age, failed: ['web'] })).toEqual(['nightly']);
	expect(order(null, { age, failed: [] })).toEqual([]);
	expect(order(null)).toEqual([]);
});
