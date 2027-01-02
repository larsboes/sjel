import { expect, test } from 'bun:test';
import { similarOf, similarTasks, similarTo } from './similar.js';

const find = (...names: (string | [string, string])[]) => {
	const records = names.map((one, n) => ({ id: String(n), name: typeof one === 'string' ? one : one[0], revision: '', text: '', fields: typeof one === 'string' ? {} : { status: one[1] } }));
	const all = similarTasks(records);
	// The page of one task asks only for itself and must say the same.
	for (const { id } of records) expect(similarOf(id, records)).toEqual(all[id] ?? []);
	return all;
};

test('names with the same topic are similar, whatever the verb, the year or the ending', () => {
	expect(find('File the 2029 lantern return', 'Prepare the 2030 lantern return', 'Water the fern')).toEqual({ 0: ['1'], 1: ['0'] });
	expect(find('Buy brake pads', 'Replace the brake pads')).toEqual({ 0: ['1'], 1: ['0'] });
	expect(find('Fotokiste ordnen', 'Die Fotokisten ordnen')).toEqual({ 0: ['1'], 1: ['0'] });
});

test('a shared verb or one shared word of many is not enough', () => {
	expect(find('Read about lenses', 'Read about glazes')).toEqual({});
	expect(find('Call the harbour office', 'Paint the harbour boat shed door')).toEqual({});
	expect(find('Buy', 'Buy')).toEqual({});
});

test('a word of many tasks says little, and finished tasks do not count', () => {
	const many = Array.from({ length: 12 }, (_, n) => `Lumen ${['oar', 'sail', 'rope', 'hull', 'mast', 'keel', 'deck', 'helm', 'bow', 'stern', 'tiller', 'jib'][n]}`);
	expect(find(...many)).toEqual({});
	expect(find('Oil the bench', ['Oil the bench', 'done'], ['Oil the bench', 'idea'])).toEqual({ 0: ['2'], 2: ['0'] });
	expect(find('Oil the bench', 'Oil the bench', 'Oil the bench', 'Oil the bench', 'Oil the bench')[0]).toHaveLength(3);
});

test('a name that somebody types finds the task it may repeat', () => {
	const tasks = ['Replace the brake pads', 'Water the fern', 'Order lamp oil'].map((name, n) => ({ id: String(n), name }));
	const typed = (name: string) => similarTo(name, tasks).map(({ name }) => name);
	expect(typed('Brake pads')).toEqual(['Replace the brake pads']);
	expect(typed('Buy')).toEqual([]);
	expect(typed('')).toEqual([]);
	expect(typed('Paint the shed')).toEqual([]);
	expect(similarTo('Brake pads', [])).toEqual([]);
});
