import { expect, test } from 'bun:test';
import { observed, newest } from './comparison.js';
import { monthIndex } from './scenario.js';
import { finance } from '#lib/server/overview/finance.js';
import { attribution, brokerHistory, funding, period, plannedFunding, sumActivity, timeline } from './returns.js';

const start = {
	day: '2030-01-02', series: 'one', since: '2030-01-01', deposits: 10000, withdrawals: 0,
	cash: 2000, securities: 8000, trades: -8000, dividends: 0, interest: 0, taxes: 0, fees: 0, other: 0,
	moved_in: 0, moved_out: 0, gain: 0, continuous: false, pairs: 0, unresolved: 0
};
const end = {
	...start, day: '2030-02-02', deposits: 14000, withdrawals: 1000, moved_out: 500,
	trades: -11000, cash: 1600, dividends: 100, securities: 11300, gain: 400, continuous: true
};
const points = [start, end];

test('funding and investment gain explain the full change including uninvested cash', () => {
	const report = { account: 'fund', ready: true, rejected_days: [], points, books: [], estimates: null, daily: null };
	const input = { schema_version: 1, generated: '2030-02-02' };
	expect(finance(input, '').broker_returns).toBeNull();
	expect(finance({ ...input, broker_returns: report }, '').broker_returns).toEqual({
		...report, portfolio: [], statements: null, reconciliation: null
	});
	expect(period(points, 0, 1)).toMatchObject({
		deposits: 4000, withdrawals: 1000, overnight: -500, net: 2500, change: 2900, gain: 400, cashChange: -400
	});
	expect(funding(sumActivity([end]))).toBe(12500);
	expect(period(points, -1, 1)?.gain).toBe(400);
	expect(period([{ ...start, gain: null }], -1, 0)?.gain).toBeNull();
});

test('statement metadata stays separate from funding and excludes mailbox details', () => {
	const statements = { count: 2, state: 'login', latest: null, checked: null, attempt: '2030-02-02' };
	const row = { day: start.day, change: -9, gap: -9, interest: 0, taxes: 0, refunds: 0,
		remaining: -9, reviewed: true, transfer: true };
	const input = { schema_version: 1, generated: '2030-02-02', broker_returns: {
		account: 'fund', ready: true, rejected_days: [], points, books: [],
		statements: { ...statements, recipient: 'private' },
		reconciliation: { posted: 10000, implied: 10009, through: end.day, reviewed: end.day,
			changes: [{ ...row, finding: 'private' }] }
	} };
	const report = finance(input, '').broker_returns!;
	expect(report.statements).toEqual(statements);
	expect(report.reconciliation?.changes).toEqual([row]);
	expect(period(report.points, 0, 1)?.gain).toBe(400);
});

test('an estimate never replaces a measured point or mixes different portfolios', () => {
	const report = {
		account: 'fund', ready: true, rejected_days: [], books: [], daily: null, portfolio: [],
		reconciliation: null, statements: null,
		points: [{ ...start, day: '2029-01-01', series: 'other' }, ...points],
		estimates: { priced: 1, instruments: 1, missing_months: [], values: [
			{ day: start.day, cash: 0, securities: 1, possible_basis: null, verified_adjustments: [] },
			{ day: '2029-12-01', cash: 300, securities: 1200, possible_basis: null,
				verified_adjustments: [{ factor: 3, extra: 800 }] }
		] }
	};
	expect(timeline(report).map((p) => [p.day, p.source, p.value])).toEqual([
		['2029-12-01', 'Estimate', 1500], [start.day, 'Snapshot', 10000], [end.day, 'Snapshot', 12900]
	]);
	const actual = timeline({ ...report, portfolio: [
		{ day: start.day, broker: 0 }, { day: '2030-01-03', broker: 0 }
	] });
	expect(actual[1]).toMatchObject({ value: 0, source: 'Scalable', estimate: 1, difference: 1, snapshot: start });
	expect(actual[2]).toMatchObject({ repeated: true, difference: null });
	expect(actual[0]).toMatchObject({ value: 1500, original: 700, estimate: 1500 });
	const matched = timeline({ ...report, portfolio: [{ day: '2029-12-01', broker: 1590 }] });
	expect(matched[0]).toMatchObject({ value: 1590, original: 700, estimate: 1500, difference: -90 });
});

test('a later failed export leaves the month without a performance comparison', () => {
	const month = monthIndex(end.day);
	const plan = { start: month, end: month, today: start.day, balances: [12000] };
	const history = brokerHistory(points, 'fund', ['2030-02-25']);
	expect(observed(plan, history, 'fund', '2030-02-28')[0]).toMatchObject({
		day: '2030-02-25', actual: null, issue: 'Missing value'
	});
});

test('planned funding includes only paid goals and excludes the starting month contribution', () => {
	const scenario = {
		start: 1, monthly: 20, gaps: [{ month: 2, gap: 5 }],
		withdrawals: [{ id: 'a', name: 'Course', due: null, source: 'life' as const, delayed: false, month: 2, amount: 25 }]
	};
	expect(plannedFunding(scenario, 1)).toBe(0);
	expect(plannedFunding(scenario, 2)).toBe(0);
	expect(plannedFunding(scenario, 3)).toBe(2000);
});

test('missing history, non-comparable portfolios and revised values never imply a gain', () => {
	const broker = { scope: 'fund', day: start.day, tracked: true };
	const s = { broker, initial: 100 };
	expect(brokerHistory(points, 'fund')[1]?.value_eur).toBe('129.00');
	expect(attribution(s, points, 'fund', end.day, 12900)?.gain).toBe(400);
	expect(attribution(s, points, 'elsewhere', end.day, 12900)).toBeNull();
	expect(attribution(s, points, 'fund', end.day, 12901)).toBeNull();
	expect(attribution({ ...s, initial: 99 }, points, 'fund', end.day, 12900)).toBeNull();
	expect(attribution({ broker: null, initial: 100 }, points, 'fund', end.day, 12900)).toBeNull();
	const old = { broker: { ...broker, tracked: false }, initial: 80 };
	expect(attribution(old, points, 'fund', end.day, 11300)?.cashChange).toBe(-400);
	expect(period([start, { ...end, series: 'other' }], 0, 1)).toBeNull();
	const broken = [start, { ...end, continuous: false }, { ...end, day: '2030-03-02' }];
	expect(period(broken, 0, 2)).toBeNull();
	expect(period(broken, 1, 2)?.gain).toBe(0);
});

test('a page load that began before a change does not bring the older version back', () => {
	const version = (id: string, revision: number, archived = false) => ({ id, revision, archived, savedAt: `2031-01-0${id}` });
	const answered = [version('2', 1, true), version('1', 0)];
	expect(newest([version('2', 0), version('1', 0)], answered)).toEqual(answered);
	// A later load knows more: a third one, and the second one back again.
	expect(newest([version('3', 0), version('2', 2), version('1', 0)], answered)).toEqual([version('3', 0), version('2', 2), version('1', 0)]);
	expect(newest([], answered)).toEqual(answered);
});
