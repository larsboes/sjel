import { expect, test } from 'bun:test';
import { EVERY_SOURCE, filtered, search } from './filter.js';
import { SOURCES, sourceOf } from './relations.js';
import type { ExploreLink, ExploreNode } from './types.js';

const node = (id: string, kind = 'place', more: Partial<ExploreNode> = {}): ExploreNode => ({ id, kind, label: id, detail: '', ...more });
const link = (from: string, to: string, more: Partial<ExploreLink> = {}): ExploreLink => ({ from, to, relation: 'stop', label: 'Stop', ...more });
const nodes = [node('trip', 'trip'), node('port'), node('hill'), node('film', 'film'), node('alone')];
const links = [link('trip', 'port'), link('trip', 'hill', { inferred: true }), link('film', 'trip', { relation: 'film' })];
const plain = { hidden: new Set<string>(), sources: EVERY_SOURCE, linkedOnly: false };
const shown = (filter: Partial<typeof plain>) => [...filtered(nodes, links, { ...plain, ...filter }).shown];

test('each link has one source, and a guess is found by the app', () => {
	expect(links.map(sourceOf)).toEqual(['record', 'found', 'confirmed']);
	expect(sourceOf(link('a', 'b', { relation: 'uses' }))).toBe('inventory');
});

test('kinds, sources and links decide together what every view shows', () => {
	expect(shown({})).toHaveLength(5);
	expect(shown({ hidden: new Set(['Places']) })).toEqual(['trip', 'film']);
	expect(shown({ linkedOnly: true }).sort()).toEqual(['film', 'hill', 'port', 'trip']);
	expect(shown({ linkedOnly: true, hidden: new Set(['Trips']) })).toEqual([]);
	const confirmed = filtered(nodes, links, { ...plain, linkedOnly: true, sources: 1 << SOURCES.indexOf('confirmed') });
	expect([...confirmed.shown].sort()).toEqual(['film', 'trip']);
	expect(confirmed.links).toHaveLength(1);
});

test('a search needs every word, and a name that starts with it comes first', () => {
	const list = [node('b', 'place', { label: 'Old harbour' }), node('c', 'place', { label: 'Pier', detail: 'Harbour town' }), node('a', 'place', { label: 'Harbour hall' })];
	expect(search(list, 'harbour').map((n) => n.id)).toEqual(['a', 'b', 'c']);
	expect(search(list, ' hall  HARB').map((n) => n.id)).toEqual(['a']);
	expect(search(list, '  ')).toEqual([]);
	expect(search(list, 'nothing')).toEqual([]);
});
