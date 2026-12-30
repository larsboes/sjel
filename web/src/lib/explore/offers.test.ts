import { expect, test } from 'bun:test';
import { offered as offeredByModel } from '#lib/server/records/model.js';
import { keepChoice, readChoice } from './memory.js';
import { describe, offersFor, tripsFor } from './offers.js';
import type { ExploreNode } from './types.js';

const offered = offeredByModel();
const node = (kind: string, state?: Record<string, string>, more: Partial<ExploreNode> = {}): ExploreNode => ({ id: `${kind}:1`, kind, label: kind, detail: '', state, ...more });
const labels = (one: ExploreNode) => offersFor(one, offered).map((offer) => offer.label + (offer.current ? ' (now)' : ''));

test('a record offers only what fits its state', () => {
	expect(labels(node('event', { verdict: '' }))).toEqual(['Go', 'Maybe', 'Not']);
	expect(labels(node('event', { verdict: 'maybe' }))).toEqual(['Go', 'Maybe (now)', 'Not', 'No verdict']);
	expect(labels(node('task', { status: 'open', due: '' }))).toEqual(['Finish', 'Due date']);
	expect(labels(node('task', { status: 'idea', due: '' }))).toEqual(['Finish', 'Make a task']);
	expect(labels(node('task', { status: 'done', due: '' }))).toEqual(['Open again']);
	expect(labels(node('goal', { status: 'open', focus: 'no' }))).toEqual(['Put in focus']);
	expect(labels(node('goal', { status: 'done', focus: 'no' }))).toEqual([]);
	expect(offersFor(node('place', {}), offered)).toMatchObject([{ action: 'save-for-trip', asks: { name: 'trip', type: 'id' } }]);
	// The vault owns it, a kind without actions, and a person.
	for (const one of [node('place'), node('film', {}), node('person', {})]) expect(labels(one)).toEqual([]);
});

test('a place goes into the next trip first, and never twice', () => {
	const trip = (id: string, start?: string, sample = false) => node('trip', undefined, { id: `trip:${id}`, label: id, start, end: start, sample });
	const trips = [trip('old', '2029-01-01'), trip('later', '2030-09-01'), trip('older', '2028-01-01'), trip('someday'), trip('next', '2030-05-01'), trip('has it', '2030-06-01'), trip('goes there', '2030-06-02'), trip('example', '2030-07-01', true)];
	const saved = [{ from: 'trip:has it', to: 'place:1', relation: 'saved' as const, label: '' }, { from: 'trip:goes there', to: 'place:1', relation: 'stop' as const, label: '' }];
	expect(tripsFor('place:1', trips, saved, '2030-04-01').map((one) => one.label)).toEqual(['next', 'later', 'someday', 'old', 'older']);
});

test('one line says what changes', () => {
	const line = (field: { name: string; label: string; before: unknown; after: unknown }, unset = {}) =>
		describe([{ kind: 'events', id: '1', name: 'Fair', state: 'changed', fields: [field] }], unset, (id) => (id === 't1' ? 'Winter cabin' : undefined));
	expect(line({ name: 'verdict', label: 'Verdict', before: 'maybe', after: 'go' })).toBe('Verdict: Maybe → Go');
	expect(line({ name: 'verdict', label: 'Verdict', before: null, after: 'go' })).toBe('Verdict: none → Go');
	expect(line({ name: 'due', label: 'Due', before: '2030-03-04', after: null })).toBe('Due: 4 Mar 2030 → none');
	expect(line({ name: 'focus', label: 'In focus', before: null, after: 'yes' }, { focus: 'no' })).toBe('In focus: No → Yes');
	expect(line({ name: 'saved_for_trips', label: 'Saved for trips', before: ['t0'], after: ['t0', 't1'] })).toBe('Saved for trips: + Winter cabin');
	expect(line({ name: 'saved_for_trips', label: 'Saved for trips', before: null, after: ['t1'] })).toBe('Saved for trips: + Winter cabin');
	expect(describe([], {}, () => undefined)).toBe('');
});

test('the device remembers a scope and a view, and nothing else', () => {
	const page = { cookie: '' };
	Object.assign(globalThis, { document: page });
	keepChoice({ scope: 'All', view: 'list' });
	Reflect.deleteProperty(globalThis, 'document');
	expect(page.cookie).toStartWith('sjel-explore=All.list; Path=/explore;');
	expect(readChoice('All.list')).toEqual({ scope: 'All', view: 'list' });
	for (const wrong of [undefined, '', 'All', 'People.list', 'All.person:1']) expect(readChoice(wrong)).toBeUndefined();
});
