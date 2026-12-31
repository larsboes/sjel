import { expect, test } from 'bun:test';
import { between, dateOf, dayNumber, groupDays, layLane, leadOf, mondayOf, point, timeOn, whenOf, zoomStart, type Item, type Mark, type Scale } from './timeline.js';

const DAY = dayNumber('2030-01-08');
const item = (title: string, from: number, until: number, more: Partial<Item> = {}): Item => ({ key: title, title, from, until, timed: !Number.isInteger(from) || from === until, detail: '', href: '/', ...more });
const scale = (days: number, width = 1000): Scale => ({ first: DAY, last: DAY + days, day: width / days, exact: days < 7 });
const hour = (n: number) => n / 24;

/** No two marks of a lane share a pixel, and none is left out. */
function clean(marks: Mark[]) {
	for (const a of marks)
		for (const b of marks) if (a !== b && a.track === b.track) expect(a.left + a.width <= b.left || b.left + b.width <= a.left).toBe(true);
}

test('a place in time is the clock of Berlin, also when summer time starts and ends', () => {
	expect(point(Date.parse('2030-01-08T11:00:00Z'))).toBe(DAY + 0.5);
	expect(point(Date.parse('2030-07-08T10:00:00Z'))).toBe(dayNumber('2030-07-08') + 0.5);
	// 23:30 in UTC is the next day in Berlin.
	expect(dateOf(point(Date.parse('2030-01-08T23:30:00Z')))).toBe('2030-01-09');
	// The day in March has 23 hours and the one in October 25. Both are one day wide.
	for (const [start, end, date] of [['2030-03-30T23:00:00Z', '2030-03-31T22:00:00Z', '2030-03-31'], ['2030-10-26T22:00:00Z', '2030-10-27T23:00:00Z', '2030-10-27']] as const)
		expect(between(Date.parse(start), Date.parse(end))).toEqual({ from: dayNumber(date), until: dayNumber(date) + 1 });
	// From 02:50 to 02:10 on the clock, because the hour comes twice.
	const twice = between(Date.parse('2030-10-27T00:50:00Z'), Date.parse('2030-10-27T01:10:00Z'));
	expect(twice.until).toBe(twice.from);
});

test('a week starts on Monday, over the end of a year too', () => {
	expect(['2030-01-07', '2030-01-13', '2030-01-14', '2031-01-01'].map((date) => dateOf(mondayOf(dayNumber(date))))).toEqual(['2030-01-07', '2030-01-07', '2030-01-14', '2030-12-30']);
	expect(dateOf(mondayOf(dayNumber('2030-01-13') + 0.99))).toBe('2030-01-07');
});

test('the text says the days or the times', () => {
	expect(whenOf(item('Due', DAY, DAY + 1))).toBe('Tue 8 Jan');
	expect(whenOf(item('Trip', DAY, DAY + 3))).toBe('8–10 Jan 2030');
	expect(whenOf(item('Call', DAY + hour(14.25), DAY + hour(14.75)))).toBe('Tue 8 Jan, 14:15 – 14:45');
	expect(whenOf(item('Backup', DAY + hour(3), DAY + hour(3)))).toBe('Tue 8 Jan, 03:00');
	expect(whenOf(item('Party', DAY + hour(20), DAY + 1))).toBe('Tue 8 Jan, 20:00 – 24:00');
	const night = item('Night train', DAY + hour(22), DAY + 1 + hour(6));
	expect(whenOf(night)).toBe('Tue 8 Jan, 22:00 – Wed 9 Jan, 06:00');
	expect([timeOn(DAY, night), timeOn(DAY + 1, night)]).toEqual(['22:00 →', 'Until 06:00']);
});

test('items at the same time stand below each other, and a free track is used again', () => {
	const { marks, tracks } = layLane([item('A', DAY + hour(9), DAY + hour(10)), item('B', DAY + hour(9.5), DAY + hour(11)), item('C', DAY + 2 + hour(9), DAY + 2 + hour(10))], 'bar', scale(3));
	expect(marks.map(({ item, track }) => [item.title, track])).toEqual([['A', 0], ['B', 1], ['C', 0]]);
	expect(tracks).toBe(2);
	expect(marks[0]!.left).toBeCloseTo((9 / 24 / 3) * 1000);
	clean(marks);
});

test('a full lane cuts the texts, and still shows each item in its own place', () => {
	const many = Array.from({ length: 60 }, (_, i) => item(`Appointment ${i}`, DAY + Math.floor(i / 6) + hour(9 + (i % 6)), DAY + Math.floor(i / 6) + hour(10 + (i % 6))));
	for (const days of [3, 14, 42, 91]) {
		const { marks } = layLane(many, 'bar', scale(days));
		expect(marks).toHaveLength(many.filter(({ from }) => from < DAY + days).length);
		clean(marks);
	}
	const { marks, tracks } = layLane(many, 'bar', scale(91));
	expect([tracks, marks[0]!.text]).toEqual([6, null]);
	// A few of them keep their names at the same zoom.
	expect(layLane(many.slice(0, 3), 'bar', scale(91)).marks.every(({ text }) => text !== null)).toBe(true);
});

test('only what touches the days is drawn, and a longer item is cut at their edges', () => {
	const { marks } = layLane([item('Before', DAY - 2, DAY), item('Over', DAY - 5, DAY + 2), item('After', DAY + 14, DAY + 15)], 'bar', scale(14, 1400));
	expect(marks.map(({ item, left, bar }) => [item.title, left, bar])).toEqual([['Over', 0, 198]]);
});

test('named rows keep their place, also without an item', () => {
	const run = (row: string, day: number) => item(`${row} ${day}`, DAY + day + hour(3), DAY + day + hour(3), { row });
	const { marks, rows, tracks } = layLane([run('Second', 1), run('Second', 1.001), run('Second', 2)], 'dot', scale(14), ['First', 'Second', 'Third']);
	expect(rows).toEqual([{ name: 'First', track: 0 }, { name: 'Second', track: 1 }, { name: 'Third', track: 3 }]);
	expect([tracks, ...marks.map(({ track }) => track)]).toEqual([4, 1, 2, 1]);
	clean(marks);
});

test('another zoom keeps today at its place, and a day far away as the first one', () => {
	const first = DAY - leadOf(14);
	expect(zoomStart(first, 14, 42, DAY)).toBe(DAY - leadOf(42));
	expect(zoomStart(DAY + 30, 14, 91, DAY)).toBe(DAY + 30);
	expect(zoomStart(DAY - 14, 14, 3, DAY)).toBe(DAY - 14);
});

test('the list joins free days, names what goes on over them and never calls an unknown day free', () => {
	const entries = [item('Trip', DAY - 1, DAY + 3), item('Dentist', DAY + 1 + hour(9), DAY + 1 + hour(10)), item('Due', DAY + 5, DAY + 6)].map((one) => ({ ...one, kind: 'x' }));
	const groups = groupDays(entries, DAY, 8, (day) => day < DAY + 7);
	expect(groups.map((group) => ('items' in group ? group.items.map(({ title }) => title) : [group.until - group.day, group.under, group.known]))).toEqual([
		['Trip'], ['Dentist'], [1, 'Trip', true], [2, '', true], ['Due'], [1, '', true], [1, '', false]
	]);
});
