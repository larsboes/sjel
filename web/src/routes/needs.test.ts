import { expect, test } from 'bun:test';
import { job } from '../../test/queue.js';
import type { Job } from '#lib/queue/model.js';
import { needsOf } from './needs.js';

const now = 1_800_000_000;
const failed = (index: number, minutes: number) =>
	job(now, index, 'own/app', `kind-${index}`, 'failed', { endedAt: now - minutes * 60 }) as Job;
const decision = (id: string, urgent = false) => ({ id, target: id, title: id, why: '', command: '', urgent, answers: [], evidence: '' });
const fix = (name: string, severity: string) => ({ package: name, current: '1', latest: '2', severity, reason: '', projects: [] });
const order = (...input: Parameters<typeof needsOf>) => needsOf(...input).map(({ kind, id }) => (kind === 'job' ? Number.parseInt(id, 16) : id));

test('the most serious comes first, whichever source it has', () => {
	const found = { items: [decision('review'), decision('leak', true)], fixes: [fix('a', 'critical'), fix('b', 'high'), fix('c', 'low'), fix('d', '')] };
	expect(order(found, [failed(1, 30), failed(2, 10)], now)).toEqual(['leak', 'a@2', 'b@2', 2, 1, 'review', 'c@2', 'd@2']);
});

test('failed jobs show without a scan, and nothing open gives an empty list', () => {
	expect(order(null, [failed(1, 30)], now)).toEqual([1]);
	expect(order(null, [failed(1, 25 * 60)], now)).toEqual([]);
});

test('a failed nightly run stays visible even without the queue or scan, a pass stays with the machines', () => {
	const age = { name: 'nightly', label: 'Nightly checks', state: 'old', at: 1, age: '2 days ago', time: '' } as const;
	expect(order(null, [], now, { age, failed: ['web'] })).toEqual(['nightly']);
	expect(order(null, [], now, { age, failed: [] })).toEqual([]);
});
