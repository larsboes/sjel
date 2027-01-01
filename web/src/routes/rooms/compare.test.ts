import { expect, test } from 'bun:test';
import { Mesh, MeshStandardMaterial } from 'three';
import { summaryOf, type Thing } from './compare.js';
import type { Piece } from './plan.js';
import { tintOf } from './tint.js';
import { bodyOf } from './[flat]/[stamp]/furniture.js';

test('words of a shop become a colour', () => {
	const same = (a: string, b: string) => expect(tintOf(a)).toBe(tintOf(b));
	expect(tintOf('walnut effect, brown')).toBe('#6f4c36');
	same('Schrank, Nussbaum-Optik', 'walnut');
	same('Tisch, schwarz – eichefarben', 'oak');
	same('Stuhl in schwarzem Mesh, grau', 'black');
	same('Regal weiß', 'Weiss');
	same('dunkles Holz', 'dark wood');
	same('hellgrau', 'light grey');
	expect(tintOf('light grey') > tintOf('grey')).toBe(true);
	expect(tintOf('dark oak') < tintOf('oak')).toBe(true);
	expect(tintOf('#A1B2C3, oak')).toBe('#a1b2c3');
});

test('words that only contain a colour are no colour', () => {
	for (const text of ['', 'Blackout curtain', 'Dashboard', 'Predator', 'Brotkasten', 'Washbasin', 'Pineapple', 'Verdunkelung', 'Greenhouse']) expect([text, tintOf(text)]).toEqual([text, '']);
});

const colours = (label: string, h: number, tint?: string) => {
	const found = new Set<string>();
	bodyOf(label, { w: 1, d: 0.4, h }, false, tint).traverse((part) => {
		if (part instanceof Mesh && part.material instanceof MeshStandardMaterial) found.add(`#${part.material.color.getHexString()}`);
	});
	return found;
};
test('a tint colours the body of each kind and leaves its handles', () => {
	for (const [label, h] of [['Cabinet', 0.9], ['Cabinet', 1.9], ['Sofa', 0.8], ['Chair', 0.9], ['Table', 0.7], ['Bed', 0.6], ['Fridge', 1.8], ['Television', 0.6], ['Rug table', 0.02], ['Thing', 1]] as const) {
		expect([label, colours(label, h).has('#6f4c36')]).toEqual([label, false]);
		expect([label, colours(label, h, '#6f4c36').has('#6f4c36')]).toEqual([label, true]);
	}
	expect(colours('Cabinet', 0.9, '#6f4c36').has('#b9c0c2')).toBe(true);
	// The next piece of the same kind has its own colour again.
	expect(colours('Cabinet', 0.9).has('#f1eee8')).toBe(true);
});

const piece = (id: string, over: Partial<Piece> = {}): Piece => ({ id, label: 'Chair', item: '', x: 0, y: 0, w: 1, d: 1, h: 1, turn: 0, away: false, added: false, ...over });
const thing = (id: string, over: Partial<Thing> = {}): Thing => ({ id, name: id, wish: true, w: 1, d: 1, h: 1, tint: '', price: null, ...over });
test('a layout costs its wishes, and names what has no price', () => {
	const scan = [piece('a'), piece('b'), piece('c', { label: 'Sofa' })];
	const add = (id: string, item: string) => piece(id, { item, label: id, added: true });
	const things = [thing('shelf', { price: 149.5 }), thing('lamp'), thing('desk', { wish: false, price: 300 })];
	const pieces = [piece('a', { x: 1 }), piece('b', { turn: 90 }), piece('c', { label: 'Sofa', away: true }), add('1', 'shelf'), add('2', 'shelf'), add('3', 'lamp'), add('4', 'desk'), add('5', '')];
	const found = summaryOf(pieces, scan, things);
	expect(found).toMatchObject({ cost: 299, unpriced: 2, moved: '2 × Chair', away: 'Sofa' });
	expect(found.added.map((a) => [a.owned, a.price])).toEqual([[false, 149.5], [false, 149.5], [false, null], [true, 0], [false, null]]);
	expect(summaryOf(scan, scan, things)).toEqual({ cost: 0, unpriced: 0, added: [], moved: '', away: '' });
});
