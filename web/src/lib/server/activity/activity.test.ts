import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { SnapshotStore } from '../overview/snapshots.js';
import { loadAll } from '../overview/views.js';
import { repositoriesIn, workshop } from '../projects/workshop.js';
import { activityOf } from './activity.js';

const NOW = Date.parse('2030-01-02T12:00:00Z');
const MINUTE = 60_000;
const sent = (more: object = {}) => ({
	schema_version: 1,
	generated: '2030-01-02T13:00:00+01:00',
	problems: [],
	repos: [
		{
			path: 'own/shed', branch: null, commit: { id: 'aaaaaaa', subject: 'Invented', at: NOW }, changed: 0, ahead: 0,
			agents: [{ agent: 'claude', title: 'A private title', turn: 'agent', live: true, at: NOW }],
			checks: { state: 'passed', commit: 'aaaaaaa', at: NOW, url: 'javascript:alert(1)' }, release: null
		}
	],
	jobs: [{ name: 'night-check', state: 'failed', exit: 1 }],
	nodes: [{ name: 'pc', state: 'off', on_demand: true, generated: null, alerts: 0, failed: 0, services: [] }],
	...more
});

let folder: string, store: SnapshotStore;
const put = (data: object) => store.put('activity', Buffer.from(JSON.stringify(data)));
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'activity-'));
	store = new SnapshotStore(folder);
});
afterEach(() => rmSync(folder, { recursive: true }));

test('the activity is current for 15 minutes', () => {
	expect(activityOf(store, NOW)).toMatchObject({ data: null, live: { state: 'missing', at: null, problems: [] } });
	expect(activityOf(store, NOW).glance(['own/shed'])).toBeNull();
	put(sent({ problems: ['GitHub: no answer for own/shed'] }));
	expect(activityOf(store, NOW + 15 * MINUTE)).toMatchObject({ age: { label: 'Live activity', state: 'ok', age: '15 minutes ago' }, live: { at: NOW, problems: ['GitHub: no answer for own/shed'] } });
	expect(activityOf(store, NOW + 16 * MINUTE).live.state).toBe('old');
});

test('the line of a project has no title, and a wrong address is no link', () => {
	put(sent());
	const { of, glance } = activityOf(store, NOW);
	expect(JSON.stringify(glance(['own/shed']))).not.toContain('private');
	expect(of(['own/shed'])[0]!.checks!.url).toBeNull();
	expect(of(['own'])).toEqual([]);
});

test('an unknown state is refused, and the last good file stays', () => {
	put(sent());
	const [repo] = sent().repos;
	expect(() => put(sent({ repos: [{ ...repo, checks: { ...repo!.checks, state: 'fine' } }] }))).toThrow('repos[0].checks.state');
	expect(() => put(sent({ nodes: [{ ...sent().nodes[0], state: 'maybe' }] }))).toThrow('nodes[0].state');
	expect(activityOf(store, NOW).data!.repos).toHaveLength(1);
});

test('a repository without a package also belongs to a project and has a page', () => {
	put(sent());
	const all = loadAll(store);
	expect(repositoriesIn(all, store).names).toEqual(['own/shed']);
	expect(workshop(all, store, ['own/shed'])!.repositories[0]!.href).toBe('/projects/own/shed');
});
