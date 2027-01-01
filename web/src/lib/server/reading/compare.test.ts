import { expect, test } from 'bun:test';
import { readingLink } from '#lib/reading.js';
import { stack, stars } from '../../../../test/fixtures.js';
import { SCHEMAS } from '../overview/schemas.js';
import type { Reading } from '../records/reading.js';
import { readingCatalog } from './compare.js';

const inventory = () => ({ stack: SCHEMAS.stack(stack, ''), stars: SCHEMAS.stars(stars, '') });
function save(url: string, name = url, reason = ''): Reading {
	return { id: 'id', name, revision: 'r', text: '', fields: {
		...readingLink(url)!, status: 'unread', reason, source: 'Web', saved_at: '', captures: []
	} };
}

test('repository identity folds package uses into one map technology and follows the recorded alternative', () => {
	const { compare, options } = readingCatalog(inventory());
	const match = compare(save('https://github.com/Example/ALPHA.git/'));
	expect(match.known).toMatchObject({
		id: 'technology:Alpha/UI', node: 'technology:Alpha/UI', href: '/map?at=technology%3AAlpha%2FUI', name: 'Alpha/UI',
		projects: ['own/auto'], installed: '1.1.0', license: 'MIT', language: 'TypeScript', findings: 2, urgent: true,
		verdict: 'adopt', proposed: false, starred: true, repository: 'example/alpha', pushed_at: stars.repositories[0]!.pushed
	});
	expect(options.some((o) => o.id === 'package:npm:alpha')).toBe(false);
	expect(match.alternatives.map((a) => a.name)).toEqual(['Beta']);
	expect(match.alternatives[0]!.evidence.join(' ')).toContain('alternative');
	expect(match.stackAt).toBe(stack.generated);
	expect(match.starsAt).toBe(stars.generated);
});

test('one incidental word cannot turn an unrelated tool into an alternative', () => {
	const catalog = readingCatalog(inventory());
	expect(catalog.compare(save('https://example.org/pages')).alternatives).toEqual([]);
	expect(catalog.compare(save('https://example.org/pages', 'Delta')).alternatives.some((a) => a.name === 'Alpha/UI')).toBe(false);
});

test('a starred repository and an installed tool of the same name are distinct', () => {
	const { compare } = readingCatalog(inventory());
	const { known } = compare(save('https://github.com/example/beta'));
	expect(known).toMatchObject({ starred: true, node: '', installed: '', projects: [], findings: null });
	expect(compare(save('https://github.com/another/beta')).known).toBeNull();
	const issue = compare(save('https://github.com/example/alpha/issues/1'));
	expect(issue.known).toBeNull();
	expect(issue.alternatives[0]?.node).toBe('technology:Alpha/UI');
});

test('new formatter surfaces a current tool by purpose, explains migration scope and names a trial', () => {
	const all = inventory();
	all.stack.technologies[0]!.use = 'Format source files';
	all.stars.repositories[1]!.topics = ['formatter'];
	const result = readingCatalog(all).compare(save('https://github.com/new/extra'), {
		topics: ['formatter'], license: 'Apache-2.0', language: 'Rust', archived: true
	});
	expect(result.known).toBeNull();
	expect(result.alternatives[0]?.name).toBe('Alpha/UI');
	expect(result.alternatives[0]?.evidence.join(' ')).toContain('format');
	expect(result.area).toBe('User interfaces');
	expect(result.trial).toContain('diagnostics');
	const why = result.differences.join(' ');
	for (const text of ['MIT', 'Apache-2.0', 'Rust', 'TypeScript', 'own/auto', 'archived']) expect(why).toContain(text);
});

test('a project tool can surface behind a named star and an installation, while a manual choice still wins', () => {
	const all = inventory();
	all.stack.technologies[0]!.use = 'Format source files';
	all.stack.technologies[0]!.instead_of = [];
	const { compare, options } = readingCatalog(all);
	const link = save('https://github.com/new/extra', 'Extra', 'Try this formatter with Beta');
	const result = compare(link);
	expect(result.alternatives.map((a) => a.name)).toEqual(['Alpha/UI', 'Beta', 'example/beta']);
	expect(result.trial).toContain('cost of switching');
	expect(result.trial).toContain('Keep Alpha/UI');
	expect(result.differences.join(' ')).toContain('own/auto');
	const picked = compare(link, null, 'github:example/beta');
	expect(picked.differences.join(' ')).toContain('No project or installation');
	expect(picked.trial).not.toContain('Keep');
	expect(options.find((o) => o.name === 'Beta')?.usage).toBe('Installed');
	expect(options.find((o) => o.name === 'example/beta')?.usage).toBe('Starred');
});

test('a paper names two tools, and another capture or a blog path can supply the only clue', () => {
	const all = inventory();
	all.stack.technologies[1]!.name = 'Beta Store';
	const { compare } = readingCatalog(all);
	const paper = save('https://arxiv.org/abs/2502.12345', 'Alpha/UI versus Beta Store');
	expect(compare(paper).known).toBeNull();
	expect(compare(paper).alternatives.map((a) => a.name).sort()).toEqual(['Alpha/UI', 'Beta Store']);
	const post = save('https://blog.example/posts/testing-delta');
	expect(compare(post).alternatives[0]?.node).toBe('package:brew:delta');
	post.fields.captures.push({ id: 'other', name: '', reason: 'How does Alpha/UI compare?', url: post.fields.url, saved_at: '', source: 'Mac' });
	expect(compare(post).alternatives.some((a) => a.name === 'Alpha/UI')).toBe(true);
});

test('a listed alternative can be absent from the inventory. Project overlap only ranks tools with independent evidence', () => {
	const all = inventory();
	const tech = all.stack.technologies[0]!;
	tech.instead_of.push({ name: 'Fresh', inferred: false });
	const other = all.stack.technologies[1]!;
	other.projects = tech.projects;
	const catalog = readingCatalog(all);
	const fresh = catalog.compare(save('https://github.com/team/fresh'));
	expect(fresh.alternatives[0]?.evidence).toContain('Listed alternative to Fresh');
	expect(catalog.compare(save('https://github.com/example/alpha')).alternatives[0]!.evidence.join(' ')).toContain('own/auto');
});

test('unknowns stay empty until the owner picks a tool. A choice never alters the next result', () => {
	const link = save('https://github.com/other/unseen');
	const { compare } = readingCatalog(inventory());
	expect(compare(link, { language: 'TypeScript' }).alternatives).toEqual([]);
	const manual = compare(link, null, 'package:brew:delta');
	expect(manual.alternatives[0]).toMatchObject({ installed: '3', name: 'delta', evidence: ['Selected for comparison'] });
	expect(compare(link).alternatives).toEqual([]);
	expect(readingCatalog({ stack: null, stars: null }).compare(link)).toEqual({
		known: null, alternatives: [], area: '', trial: '', differences: [], stackAt: '', starsAt: ''
	});
});

test('rejecting a suggestion hides it unless the owner explicitly requests that comparison', () => {
	const { compare } = readingCatalog(inventory());
	const link = save('https://example.com/alpha');
	const id = 'technology:Alpha/UI';
	const ignored = new Set([id]);
	expect(compare(link).alternatives[0]!.evidence).toContain('This link is cited in the technology note');
	expect(compare(link, null, '', ignored).alternatives.some((a) => a.id === id)).toBe(false);
	expect(compare(link, null, id, ignored).alternatives[0]!.id).toBe(id);
});

test('a monorepo alone cannot identify one of several packages as the tool', () => {
	const all = inventory();
	all.stars.packages[1]!.repository = 'example/alpha';
	all.stars.repositories[0]!.technology = '';
	const result = readingCatalog(all).compare(save('https://github.com/example/alpha'));
	expect(result.known).toMatchObject({ name: 'example/alpha', node: '', projects: ['own/auto'], findings: null });
});
