import { expect, test } from 'bun:test';
import { matchesExample } from '../../../test/phone/example.js';
import { find, type Entry } from './match.js';

const entry = (kind: Entry['kind'], title: string, detail = '', more = ''): Entry => ({ kind, title, detail, more, href: `/${title}` });
const entries = [
	entry('page', 'Places'),
	entry('trip', 'Six days on the Salt Coast', '23–28 Dec 2026'),
	entry('place', 'Salt House', 'hotel'),
	entry('place', 'Café Lantern', 'food'),
	entry('item', 'Rain Jacket', 'Clothing', 'Lumo blue'),
	entry('item', 'Lantern', 'Outdoor')
];
const titles = (search: string) => find(entries, search).map((group) => [group.kind, ...group.entries.map((e) => e.title)]);

test('the best match leads, and accents and case do not matter', () => {
	expect(titles('SALT')).toEqual([['place', 'Salt House'], ['trip', 'Six days on the Salt Coast']]);
	expect(titles('lantern')).toEqual([['item', 'Lantern'], ['place', 'Café Lantern']]);
	expect(titles('cafe')).toEqual([['place', 'Café Lantern']]);
});

test('every word must occur, also in the words that are not shown', () => {
	expect(titles('jacket lumo')).toEqual([['item', 'Rain Jacket']]);
	expect(titles('jacket red')).toEqual([]);
	expect(titles('  ')).toEqual([]);
});

test('one kind never fills the whole list', () => {
	const many = Array.from({ length: 40 }, (_, i) => entry('item', `Box ${i}`));
	const [group] = find(many, 'box');
	expect(group!.entries.map((e) => e.title)).toEqual(['Box 0', 'Box 1', 'Box 2', 'Box 3', 'Box 4', 'Box 5']);
});

test('the cases that the native search must answer the same', async () => {
	const all = [
		...entries,
		...['box 10', 'Box 9', 'Box 9', 'box 9', 'Box-9', 'Box_9', 'Böx 9', 'Boxes', 'Big box', 'Mailbox', 'Box 09', '(Box) 9', 'Bo x'].map((title, i) => entry('item', title, `number ${i}`)),
		entry('project', 'own/data-kit'),
		entry('project', 'clients/kitchen'),
		entry('place', 'Straße 5', 'Zürich'),
		entry('place', 'Ærø Ferry', 'station'),
		entry('place', '한강 Park', 'walk'),
		entry('item', 'ﬁne 5² Filter', 'Kitchen', '½ inch'),
		entry('action', 'Pack for the trip', 'Six days on the Salt Coast', 'packing list bags')
	];
	const searches = ['box', 'BOX 9', 'bö', 'x', 'kit', 'data kit', 'own/', 'strasse', 'straße', 'zurich', 'ærø', '하', '한강', 'fine', '52', '1⁄2', 'salt', 'lantern', 'jacket lumo', 'jacket red', ' \u00a0pack\ttrip ', '9)', '-', ' ', ''];
	await matchesExample('search-cases', {
		entries: all,
		cases: searches.map((search) => ({ search, found: find(all, search).map((group) => [group.kind, ...group.entries.map((one) => all.indexOf(one))]) }))
	});
});
