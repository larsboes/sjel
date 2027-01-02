import { expect, test } from 'bun:test';
import type { Repository } from '#lib/server/activity/schema.js';
import { checksText, factsOf, glanceOf, happening, sessionsOf } from './live.js';

const MINUTE = 60_000;
const NOW = Date.parse('2030-01-02T12:00:00Z');
const ago = (minutes: number) => NOW - minutes * MINUTE;
const session = (more: object = {}): Repository['agents'][number] => ({ agent: 'claude', title: 'Invented', turn: 'agent', live: true, at: ago(1), ...more });
const passed = { state: 'passed', commit: 'aaaaaaa', at: ago(2), url: null } as const;
const repository = (more: Partial<Repository> = {}): Repository => ({
	path: 'own/auto', branch: 'main', commit: { id: 'aaaaaaa', subject: 'Invented', at: ago(12) }, changed: 0, ahead: 0, agents: [], checks: passed, release: null, ...more
});
const line = (repositories: Repository[], measured = ago(1), now = NOW) => factsOf(glanceOf(repositories, measured)!, now).map(({ text }) => text).join(' · ');
const now = (repositories: Repository[], measured = ago(1), at = NOW) => happening(glanceOf(repositories, measured)!, at).map(({ text }) => text).join(' · ');

test('one line says who works, the checks, the version and the age of the commit', () => {
	const one = repository({ agents: [session()], release: { name: 'v2030.01.02', at: ago(60), url: null } });
	expect(line([one])).toBe('Claude is working · checks passed · v2030.01.02 · 12 minutes ago');
	expect(line([one], ago(1), NOW + 5 * MINUTE)).toEndWith('17 minutes ago');
	expect(now([one])).toBe('Claude is working');
	expect(now([repository()])).toBe('');
	expect(line([repository({ agents: [session(), session()] })])).toStartWith('Claude is working in 2 sessions');
	expect(line([repository({ agents: [session(), session({ agent: 'agy' })] })])).toStartWith('2 agents are working');
	expect(glanceOf([], NOW)).toBeNull();
});

test('old data says nothing about now, and keeps what stays true', () => {
	const one = repository({ agents: [session()], checks: { ...passed, state: 'running' } });
	expect(now([one])).toBe('Claude is working · checks running');
	expect(now([one], ago(16))).toBe('');
	expect(line([one], ago(16))).toBe('12 minutes ago');
	expect(line([repository()], ago(16))).toBe('Checks passed · 12 minutes ago');
	expect(sessionsOf(one.agents, ago(16), NOW)).toMatchObject({ open: [], ended: [{ state: '' }] });
});

test('a session works while it is live or gave a fresh sign', () => {
	const states = (agent: object) => sessionsOf([session(agent)], ago(1), NOW);
	expect(states({ live: false }).open).toHaveLength(1);
	expect(states({ live: false, at: ago(20) }).ended).toMatchObject([{ state: 'has ended' }]);
	expect(states({ turn: 'yours', at: ago(300) }).open).toMatchObject([{ state: 'waits for you', works: false }]);
	expect(states({ turn: 'yours', live: false }).ended).toHaveLength(1);
});

test('what is not known never looks like a pass', () => {
	const old = repository({ checks: { ...passed, commit: 'bbbbbbb' } });
	expect(line([old])).toBe('12 minutes ago');
	expect(checksText(old, NOW)).toMatchObject({ text: 'Checks not known', state: 'unknown' });
	const missing = repository({ checks: { ...passed, state: 'missing' } });
	expect(line([missing])).toBe('12 minutes ago');
	expect(checksText(missing, NOW)!.text).toBe('No result of checks');
	// GitHub is silent, so nobody knows whether they still run.
	const silent = repository({ checks: { ...passed, state: 'running', at: ago(31) } });
	expect(now([silent])).toBe('');
	expect(checksText(silent, NOW)!.state).toBe('unknown');
	expect(checksText(repository({ checks: null }), NOW)).toBeNull();
	expect(checksText(repository({ checks: { ...passed, at: ago(180) } }), NOW)).toMatchObject({ text: 'Checks passed', note: 'asked 3 hours ago' });
});

test('several repositories pass only together, and have no common version', () => {
	const release = { name: 'v1.0', at: ago(60), url: null };
	const all = (state: 'passed' | 'failed' | 'missing') => [repository({ release }), repository({ path: 'own/b', checks: { ...passed, state } }), repository({ path: 'own/c', checks: null })];
	expect(line(all('passed'))).toBe('Checks passed · 12 minutes ago');
	expect(line(all('failed'))).toBe('Checks failed · 12 minutes ago');
	expect(line(all('missing'))).toBe('12 minutes ago');
});
