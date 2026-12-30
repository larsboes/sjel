import { expect, test } from 'bun:test';
import { agenda } from '#lib/server/overview/calendar.js';
import { capacity } from './capacity.js';

test('free time counts overlaps once, carries overdue work and refuses partial calendars', () => {
	const today = '2030-03-30';
	const now = Date.parse(today + 'T07:00:00Z');
	const calendar = { key: 'main', name: 'Main', primary: true, available: true };
	const events = [['09:00', '11:00'], ['10:00', '12:00']].map(([from, to]) => ({
		title: 'Busy', start: today + 'T' + from + ':00+01:00', end: today + 'T' + to + ':00+01:00', source: 'main', url: null
	}));
	const schedule = agenda({ schema: 1, calendars: [calendar], events }, today, 7);
	const tasks = [{ due: '2030-03-29', minutes: 600 }, { due: '2030-03-31', minutes: null }];
	const days = capacity(schedule, today, now, tasks)!;
	expect(days[0]).toMatchObject({ free: 575, planned: 600, short: 25, missing: 0 });
	expect(days[1]).toMatchObject({ free: 780, short: 0, missing: 1 });
	expect(capacity({ ...schedule, calendars: [{ ...calendar, available: false }] }, today, now, tasks)).toBeNull();
	expect(capacity({ ...schedule, days: schedule.days.slice(1) }, today, now, tasks)).toBeNull();
});
