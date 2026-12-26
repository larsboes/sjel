import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { focus, search } from '#lib/server/map/map.js';
import type { SnapshotName } from '#lib/server/overview/schemas.js';
import { SnapshotStore } from '#lib/server/overview/snapshots.js';
import { loadAll, packages, repositories, technologies } from '#lib/server/overview/views.js';
import { matchesExample } from '../../../../test/phone/example.js';
import { invented, LARGE } from '../../../../test/phone/invented.js';
import { toolsCopy } from '../tools/tools.js';
import { mapCopy } from './map.js';

const now = Date.parse('2030-07-01T10:00:00Z');
let folder: string;
let store: SnapshotStore;
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-map-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));

function load(files: Partial<Record<SnapshotName, unknown>>) {
	for (const [name, value] of Object.entries(files)) store.put(name as SnapshotName, new TextEncoder().encode(JSON.stringify(value)));
	return loadAll(store);
}
const small = () => load(invented({ projects: 7, technologies: 9, packages: 24, repositories: 14 }));

test('without a snapshot the map is empty, and the tools are unknown', () => {
	const all = load({});
	expect(mapCopy(all, now)).toMatchObject({ schema: 1, saved_at: now, sources: [{ name: 'stack', state: 'missing' }, { name: 'stars', state: 'missing' }], nodes: [], links: [] });
	expect(toolsCopy(all, now)).toMatchObject({ technologies: null, packages: null, repositories: null });
});

test('each link names two nodes, and what is not stated is marked', () => {
	const { nodes, links } = mapCopy(small(), now);
	expect(links.every(({ from, to }) => nodes[from] && nodes[to] && from !== to)).toBe(true);
	expect(new Set(links.map(({ relation }) => relation))).toEqual(new Set(['connects', 'instead', 'uses', 'includes']));
	expect(links.some(({ inferred }) => inferred) && links.some(({ version }) => version)).toBe(true);
	expect(JSON.stringify(links)).not.toContain('false');
});

test('the neighbours and matches that the native map must show the same', async () => {
	const all = small();
	const answer = mapCopy(all, now);
	await matchesExample('map-cases', {
		answer,
		// Beside a project, the page sorts by the findings in that project. The native map does not know them, so the order is free there.
		neighbours: Object.fromEntries(answer.nodes.map(({ id, kind }) => [id, focus(all, id)!.groups.map(({ title, side, nodes }) => {
			const ids = nodes.map((node) => node.id);
			return { title, side, ids: title === 'Technologies' && (kind === 'project' || kind === 'mac') ? ids.sort() : ids };
		})])),
		searches: ['', 'lantern', 'LANTERN', 'npm', 'own/', 'a', 'copper meadow', 'nothing'].map((text) => {
			const { count, nodes } = search(all, text, 8);
			return { text, count, ids: nodes.map(({ id }) => id) };
		})
	});
});

test('the tools and the lists that the native apps must show the same', async () => {
	const all = small();
	const texts = ['', 'lantern', 'Copper', 'velvet s', 'rust', 'nothing'];
	await matchesExample('tools-cases', {
		answer: toolsCopy(all, now),
		technologies: ['', 'adopt', 'hold'].flatMap((verdict) => texts.map((search) => ({
			search, filter: verdict, names: technologies(all.stack!, search, verdict).areas.flatMap((area) => area.technologies.map(({ name }) => name))
		}))),
		packages: ['', 'findings', 'undecided'].flatMap((state) => texts.map((search) => ({
			search, filter: state, names: packages(all.stars!, search, { state, kind: '', project: '' }, Infinity).rows.map(({ id }) => id)
		}))),
		repositories: ['', 'used', 'undecided', 'unused', 'own', 'forked', 'contributed', 'judged'].flatMap((filter) => texts.map((search) => ({
			search, filter, names: repositories(all.stars!, search, filter, Infinity).rows.map(({ name }) => name)
		})))
	});
});

test('a large map and list stay small enough for a phone', () => {
	const all = load(invented(LARGE));
	const map = mapCopy(all, now);
	expect(map.nodes.length).toBeGreaterThanOrEqual(2000);
	for (const answer of [map, toolsCopy(all, now)]) {
		const bytes = new TextEncoder().encode(JSON.stringify(answer));
		expect(bytes.length).toBeLessThan(2 * 1024 * 1024);
		expect(Bun.gzipSync(bytes).length).toBeLessThan(400 * 1024);
	}
});
