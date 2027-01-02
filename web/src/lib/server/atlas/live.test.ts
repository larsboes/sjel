import { expect, test } from 'bun:test';
import { inState, statesOf } from '#lib/atlas/live.js';
import { AtlasIndex, complete } from '#lib/atlas/model.js';
import type { Activity } from '../activity/schema.js';
import { liveOf, type Measured } from './live.js';
import { read } from './parse.js';

const NOW = Date.UTC(2029, 4, 2, 10);
const MINUTE = 60_000;
const one = (id: string, live?: string) => `{ id: ${id}, name: N, summary: s${live ? `, live: ${live}` : ''} }`;
const atlasOf = (...things: string[]) => complete(read(`things:\n${things.map((t) => `  - ${t}`).join('\n')}`, 'x.yaml'));
const report = (more = {}) => ({ report: { at: NOW - MINUTE, failures: 0, services: [{ name: 'sjel-shop', state: 'active' }, { name: 'sjel-till', state: 'failed' }], machine: { name: 'pc', temperature: 41.2, load: 0.5, memory: null }, ...more }, backups: [{ label: 'USB backup', stamp: NOW - 5 * 86_400_000, days: 2 }] });
const session = (agent: string, title: string, turn: 'agent' | 'yours', live: boolean) => ({ agent, title, turn, live, at: NOW - 60 * MINUTE });
const activity: Activity = {
	schema_version: 1, generated: '', problems: [],
	repos: [{
		path: 'bakery', branch: 'main', commit: { id: 'aaa', subject: 'x', at: NOW - MINUTE }, changed: 2, ahead: 0, release: null, checks: { state: 'passed', commit: 'aaa', at: NOW, url: null },
		agents: [session('claude', 'Bake', 'agent', true), session('pi', 'Ask', 'yours', true), session('codex', 'Old', 'agent', false)]
	}],
	jobs: [{ name: 'night', state: 'failed', exit: 3 }],
	nodes: [{ name: 'pc', state: 'off', generated: null, on_demand: true, alerts: 0, failed: 0, services: [] }, { name: 'rack', state: 'off', generated: null, on_demand: false, alerts: 0, failed: 0, services: [] }]
};
const fine: Measured = { node: report(), activity: { data: activity, at: NOW - MINUTE }, freshness: () => null };
const ask = (probe: string, measured: Measured = fine) => liveOf(atlasOf(one('service:x', probe) .replace(' }', ', runs-on: machine:m }'), one('machine:m')), measured, NOW)!.facts['service:x']![0]!;

test('each source says how a thing is', () => {
	expect(ask('here')).toMatchObject({ state: 'ok', text: '41 °C, load 0.5' });
	expect(ask('unit:sjel-shop').state).toBe('ok');
	expect(ask('unit:sjel-till').state).toBe('failed');
	expect(ask('unit:sjel-none').state).toBe('unknown');
	expect(ask('node:pc').state).toBe('off');
	expect(ask('node:rack').state).toBe('failed');
	expect(ask('job:night')).toMatchObject({ state: 'failed', text: 'The last run failed with 3' });
	expect(ask('daemon:night').state).toBe('failed');
	expect(ask('agent:claude')).toMatchObject({ state: 'running', text: 'Bake · bakery' });
	expect(ask('agent:pi')).toMatchObject({ state: 'ok', text: '1 session waits for you' });
	expect(ask('agent:codex').state).toBe('off');
	expect(ask('repo:bakery')).toMatchObject({ state: 'running', text: '1 agent at work' });
	expect(ask('backup:usb-backup').state).toBe('old');
});
test('a silent source is never fine', () => {
	const silent: Measured = { node: report({ at: NOW - 60 * MINUTE }), activity: { ...fine.activity!, at: NOW - 60 * MINUTE }, freshness: () => null };
	for (const probe of ['here', 'unit:sjel-shop', 'node:pc', 'job:night', 'daemon:night', 'agent:claude', 'repo:bakery', 'from:activity', 'snapshot:none']) {
		expect(ask(probe, silent).state).toBe('unknown');
		expect(ask(probe, { node: null, activity: null, freshness: () => null }).state).toBe('unknown');
	}
});
test('a project shows the worst state inside it, and nothing when nobody measures it', () => {
	const atlas = atlasOf(
		`{ id: project:a, name: N, summary: s, has: [${one('service:good', 'unit:sjel-shop').replace(' }', ', runs-on: machine:m }')}, ${one('service:bad', 'unit:sjel-till').replace(' }', ', runs-on: machine:m }')}] }`,
		one('project:b'), one('machine:m')
	);
	const index = new AtlasIndex(atlas);
	const live = liveOf(atlas, fine, NOW);
	expect([...statesOf(index, live)]).toEqual([['project:a', 'failed'], ['service:good', 'ok'], ['service:bad', 'failed']]);
	expect(inState(index, live, ['failed', 'old']).map(({ entity }) => entity.id)).toEqual(['service:bad']);
	expect(liveOf(atlasOf(one('project:b')), fine, NOW)).toBeNull();
});
test('a wrong "live" says where it is', () => {
	for (const probe of ['weather:x', 'unit', 'unit:']) expect(() => atlasOf(one('project:a', `"${probe}"`))).toThrow('project:a: "live" is one of');
});
test('what runs without an entry is named, so the map cannot fall behind in silence', () => {
	const atlas = atlasOf(one('service:x', '[job:night, "unit:sjel-shop"]').replace(' }', ', runs-on: machine:m }'), one('machine:m'));
	expect(liveOf(atlas, fine, NOW)!.unmapped).toEqual([{ kind: 'unit', name: 'sjel-till' }, { kind: 'repo', name: 'bakery' }]);
});
