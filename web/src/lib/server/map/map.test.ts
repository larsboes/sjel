import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fitText, focusScene, linesFrom, naturalHeight, overviewScene, share, START, textWidth, type Box } from '../../../routes/map/scene.js';
import { stack, stars } from '../../../../test/fixtures.js';
import { SnapshotStore } from '../overview/snapshots.js';
import { loadAll } from '../overview/views.js';
import { focus, overview, reviewPackages, search } from './map.js';

let folder: string;
let store: SnapshotStore;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-map-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));
const bytes = (value: unknown) => new TextEncoder().encode(JSON.stringify(value));
function load(data: { stack?: unknown; stars?: unknown }) {
	if (data.stack) store.put('stack', bytes(data.stack));
	if (data.stars) store.put('stars', bytes(data.stars));
	return loadAll(store);
}

test('the overview has the projects by folder and the technologies by area', () => {
	const all = overview(load({ stack, stars }));
	expect(all.regions.map((r) => [r.title, r.nodes.map((n) => n.label)])).toEqual([
		['My projects', ['auto']],
		['Devices', ['This Mac']],
		['User interfaces', ['Alpha/UI']],
		['Data', ['Beta']]
	]);
	expect(all.counts).toMatchObject({ projects: 1, technologies: 2, packages: 2, findings: 2, urgent: 2, updates: 0, decisions: 0 });
	expect(all.problems.map((n) => [n.label, n.findings, n.urgent])).toEqual([
		['Alpha/UI', 2, true],
		['auto', 1, true]
	]);
});

test('a technology shows what it works with, where it runs and what is wrong', () => {
	const found = focus(load({ stack, stars }), 'technology:Alpha/UI')!;
	// "Gamma" is only a word in a note, so it is no node.
	expect(found.groups.map((g) => [g.title, g.side, g.nodes.map((n) => n.id)])).toEqual([
		['Instead of', 'left', ['technology:Beta']],
		['Used in', 'right', ['project:own/auto', 'mac:This Mac']],
		['Packages', 'right', ['package:npm:alpha']]
	]);
	expect(found.groups[1]!.nodes[0]).toMatchObject({ version: '1.0.0', urgent: true });
	expect(found.problems[0]).toEqual({ text: 'alpha 1.0.0', severity: 'high', urgent: true, at: 'own/auto' });
	expect(found.page).toBe('/tools/technology/Alpha%2FUI');
	expect(focus(load({}), 'technology:Beta')!.groups.map((g) => [g.title, g.nodes[0]!.id])).toEqual([
		['Replaced by', 'technology:Alpha/UI'],
		['Used in', 'mac:This Mac']
	]);
});

test('package review links only findings at the recorded place and version', () => {
	const copy = structuredClone(stars);
	const pkg = copy.packages[0]!;
	pkg.uses.push({ by: 'own/auto', version: '2' }, ...pkg.uses);
	const all = load({ stack, stars: copy });
	const id = 'package:npm:alpha';
	expect(reviewPackages(all.stars)).toMatchObject([{ id, urgent: 1, findings: 2 }]);
	const view = focus(all, id)!;
	expect(view.versions?.map((v) => v.count)).toEqual([1, 1, 1]);
	expect(view.groups.find((g) => g.title === 'Reported here')?.nodes).toMatchObject([
		{ id: 'project:own/auto', version: '1.0.0, 2', findings: 2, urgent: true }
	]);
	expect(focus(all, id, '2')!.groups.at(-1)).toMatchObject({
		title: 'Used in', nodes: [{ id: 'project:own/auto', version: '2', findings: 0, urgent: false }]
	});
	expect(focus(all, id, 'gone')!.groups.map((g) => g.title)).toEqual(['Part of']);
	copy.packages.push({ ...pkg, id: 'other:alpha' });
	expect(focus(load({ stack, stars: copy }), id)!.groups.some((g) => g.title === 'Reported here')).toBe(false);
});

test('a project shows a package once, under its technology', () => {
	const all = load({ stack, stars });
	expect(focus(all, 'project:own/auto')!.groups.map((g) => [g.title, g.nodes.map((n) => n.id)])).toEqual([
		['Technologies', ['technology:Alpha/UI']]
	]);
	expect(focus(all, 'project:own/auto')!.page).toBe('/projects/own/auto');
	expect(focus(all, 'mac:This Mac')!.groups.at(-1)).toMatchObject({
		title: 'Other packages',
		nodes: [{ id: 'package:brew:delta' }]
	});
	expect(focus(all, 'project:own/unknown')).toBeNull();
});

test('beside a project, a mark means a finding in this project', () => {
	const next = structuredClone(stack);
	next.technologies[1]!.projects = structuredClone(next.technologies[0]!.projects);
	next.technologies[1]!.findings = [{ ...stack.technologies[0]!.findings[0]!, target: 'own/other', project: 'own/other' }];
	const [technologies] = focus(load({ stack: next }), 'project:own/auto')!.groups;
	expect(technologies!.nodes.map((n) => [n.label, n.findings])).toEqual([
		['Alpha/UI', 2],
		['Beta', 0]
	]);
});

test('one missing snapshot leaves the rest of the map', () => {
	expect(overview(load({}))).toMatchObject({ regions: [], problems: [] });
	expect(focus(load({}), 'project:own/auto')).toBeNull();
	// Without the technologies, every package stands for itself.
	const onlyStars = load({ stars });
	expect(overview(onlyStars).counts).toMatchObject({ projects: 1, technologies: 0, packages: 2, findings: 0, urgent: 0, updates: 0, decisions: 0 });
	expect(focus(onlyStars, 'project:own/auto')!.groups[0]!.nodes[0]!.id).toBe('package:npm:alpha');
});

test('a snapshot from before the project field still marks the project', () => {
	const old = structuredClone(stack);
	for (const f of old.technologies.flatMap((t) => t.findings)) delete (f as { project?: string }).project;
	expect(focus(load({ stack: old }), 'project:own/auto')!.problems).toHaveLength(2);
});

test('the search puts a name before a description, and a technology before its package', () => {
	const all = load({ stack, stars });
	expect(search(all, 'alpha', 8).nodes.map((n) => n.id)).toEqual(['technology:Alpha/UI', 'package:npm:alpha']);
	expect(search(all, 'store rows', 8).nodes.map((n) => n.label)).toEqual(['Beta']);
	expect(search(all, ' ', 8).count).toBe(0);
});

/** 150 projects, 250 technologies and 600 packages, about ten times the real map. */
function large() {
	const names = Array.from({ length: 150 }, (_, i) => `folder-${i % 6}/a project with a rather long name ${i}`);
	const technologies = Array.from({ length: 250 }, (_, i) => ({
		...stack.technologies[1]!,
		name: `Technology number ${i}`,
		area: `Area ${i % 20}`,
		connects_to: [{ name: `Technology number ${(i + 1) % 250}`, inferred: true }],
		projects: i === 0 ? names.map((name) => ({ ...stack.technologies[0]!.projects[0]!, name })) : []
	}));
	const packages = Array.from({ length: 600 }, (_, i) => ({
		...stars.packages[1]!,
		id: `npm:p${i}`,
		name: `p${i}`,
		uses: [{ by: names[0]!, version: '1' }]
	}));
	return { stack: { ...stack, technologies }, stars: { ...stars, packages }, names };
}
const overlaps = (boxes: Box[]) =>
	boxes.some((a, i) =>
		boxes.slice(i + 1).some((b) => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h)
	);

test('several hundred nodes never overlap, and every label fits its box', () => {
	const data = large();
	const all = load(data);
	const { regions } = overview(all);
	for (const [width, height] of [[288, 340], [354, 520], [676, 660], [1100, 800]] as const) {
		const scene = overviewScene(regions, width, height);
		expect(scene.placed).toHaveLength(401);
		expect(overlaps(scene.placed)).toBe(false);
		expect(overlaps(scene.regions)).toBe(false);
		expect(scene.placed.every((p) => textWidth(p.label, p.font) + textWidth(p.count, 12) <= p.w - 20)).toBe(true);
		// Readable at the start, and never wider than the view.
		expect(scene.bounds.w * START).toBeLessThanOrEqual(width);
		// A phone gives the map this height, so nothing in it needs a scroll of its own.
		expect(naturalHeight(scene, width)).toBeGreaterThan(scene.bounds.h * START);
	}
	for (const id of ['technology:Technology number 0', `project:${data.names[0]}`]) {
		const found = focus(all, id)!;
		expect(found.groups.reduce((n, g) => n + g.nodes.length, 0)).toBeGreaterThan(150);
		for (const width of [288, 354, 676]) {
			const scene = focusScene(found, width);
			expect(scene.placed.length).toBeLessThanOrEqual(19);
			expect(scene.titles.some((t) => t.more > 0)).toBe(true);
			expect(overlaps(scene.placed)).toBe(false);
			expect(scene.bounds.w).toBeLessThanOrEqual(width);
		}
	}
});

test('a column shares its places, and a long label is cut', () => {
	expect(share([600, 2, 1], 9)).toEqual([6, 2, 1]);
	expect(share([3], 9)).toEqual([3]);
	expect(fitText('short', 200)).toBe('short');
	expect(fitText('a name that is much too long', 80)).toMatch(/^a name.*…$/);
});

test('a technology shows how many projects use it, and the most used comes first', () => {
	const { regions, links } = overview(load(large()));
	const tools = regions.filter((r) => r.kind === 'tools');
	expect(tools[0]!.nodes[0]).toMatchObject({ label: 'Technology number 0', uses: 150 });
	const scene = overviewScene(regions, 1100, 800);
	const most = scene.placed.find((p) => p.id === 'technology:Technology number 0')!;
	expect(most.count).toBe('150');
	expect(most.font).toBeGreaterThan(scene.placed.find((p) => p.id === 'technology:Technology number 9')!.font);
	const ends = new Set(links.filter(([, to]) => to === most.id).map(([from]) => from));
	expect(linesFrom(scene, most.id, ends)).toHaveLength(ends.size);
	// The projects stand on the left of everything they use.
	const right = Math.max(...scene.placed.filter((p) => p.role === 'project').map((p) => p.x + p.w));
	expect(scene.placed.filter((p) => p.role === 'overview').every((p) => p.x > right)).toBe(true);
	// The projects and this Mac.
	expect(focus(load(large()), 'technology:Technology number 0')!.groups.find((g) => g.title === 'Used in')!.nodes).toHaveLength(151);
});
