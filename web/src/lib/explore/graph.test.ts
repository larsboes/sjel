import { expect, test } from 'bun:test';
import { graphScene, pathBetween, PER_PAGE, positions } from './graph.js';
import type { ExploreLink, ExploreNode } from './types.js';

const record = (id: string, kind = 'place'): ExploreNode => ({ id, kind, label: id, detail: '' });
const link = (from: string, to: string, label = 'Stop'): ExploreLink => ({ from, to, relation: 'stop', label });

test('a path can cross a repeat visit in reverse, retains edge direction and stops at four links', () => {
	const nodes = ['companion', 'spring', 'port', 'winter', 'film', 'edition'].map((id) => record(id));
	const links = [
		link('spring', 'companion', 'Joined'), link('spring', 'port'), link('winter', 'port'),
		link('film', 'winter', 'Film of trip'), link('edition', 'film'), link('port', 'spring')
	];
	const path = pathBetween(links, 'companion', 'film');
	expect(path).toEqual(['companion', 'spring', 'port', 'winter', 'film']);
	expect(pathBetween(links, 'companion', 'edition')).toEqual([]);
	expect(pathBetween(links, 'film', 'film')).toEqual(['film']);
	expect(pathBetween(links, 'missing', 'film')).toEqual([]);
	const scene = graphScene(nodes, links, 'companion', path, '', 0);
	expect(scene.marks.map((m) => m.id)).toEqual(path);
	expect(scene.edges.at(-1)).toMatchObject({ from: 'film', to: 'winter', label: 'Film of trip' });
	expect(pathBetween([...links, link('companion', 'winter')], 'companion', 'film')).toEqual(['companion', 'winter', 'film']);
});

test('missing endpoints stay out, repeats share a marker, and the trip keeps its stop order', () => {
	const nodes = [record('trip', 'trip'), record('port'), record('park')];
	const links = [
		{ ...link('trip', 'park'), order: 2 },
		{ ...link('trip', 'port'), order: 1 },
		{ ...link('trip', 'port'), order: 3 },
		link('trip', 'hidden'), link('hidden', 'trip')
	];
	const scene = graphScene(nodes, links, 'trip', [], '', 0);
	expect(scene.marks.map((m) => m.id)).toEqual(['trip', 'port', 'park']);
	expect(scene.edges.map((e) => e.label)).toEqual(['Stop +1', 'Stop']);
	expect(graphScene([], [], '', [], '', 0).marks).toEqual([]);
});

test('thousands of links stay grouped and each page exposes the next neighbours', () => {
	const packages = Array.from({ length: 2000 }, (_, i) => record('p' + i, 'package'));
	const nodes = [record('app', 'project'), ...packages];
	const links = packages.flatMap(({ id }, i) => [
		link('app', id, 'Uses'), link(id, 'p' + ((i + 1) % packages.length)), link(id, 'p' + ((i + 2) % packages.length))
	]);
	const overview = graphScene(nodes, links, '', [], '', 0);
	expect(overview.marks).toHaveLength(2);
	expect(overview.edges).toHaveLength(1);
	expect(overview.edges[0]?.count).toBe(packages.length);
	const group = overview.marks.find((m) => m.kind === 'package')!;
	expect(group.count).toBe(packages.length);
	const opened = graphScene(nodes, links, '', [], group.id, PER_PAGE);
	expect(opened.marks[1]?.id).toBe(packages[PER_PAGE]?.id);
	const last = graphScene(nodes, links, 'app', [], '', packages.length - PER_PAGE);
	expect(last.marks.at(-1)?.id).toBe(packages.at(-1)?.id);
	expect(last.edges).toHaveLength(PER_PAGE);
	expect(pathBetween(links, 'p110', 'p913')).toEqual(['p110', 'app', 'p913']);
});

test('a narrow neighbourhood keeps every tap target clear and reserves space for the controls', () => {
	for (let length = 1; length <= PER_PAGE + 1; length++) {
		const marks = Array.from({ length }, (_, i) => record('p' + i));
		const { spots } = positions(marks, false, 292, 330);
		for (const point of spots) {
			expect(point.x).toBeGreaterThan(point.w / 2);
			expect(point.x + point.w / 2).toBeLessThan(292);
			expect(point.y).toBeGreaterThan(22);
			expect(point.y + 50).toBeLessThan(270);
			for (const other of spots) {
				if (point.id === other.id) continue;
				expect(Math.abs(point.x - other.x) > point.w || Math.abs(point.y - other.y) > 74).toBeTrue();
			}
		}
	}
});
