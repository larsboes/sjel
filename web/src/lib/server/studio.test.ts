import { afterEach, beforeEach, expect, test } from 'bun:test';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { stepsOf } from '#lib/studio/plan.js';
import { studioNotes, withoutNames } from '../../../studio.js';
import { studio } from './studio.js';

const PLAN = `# Plan

**Next action (owner):** call [Bakery North](client.md).

## Order of work

1. [x] Rent a room.
2. [ ] Agreement with Bakery North. Waits for: the [landlord](x.md) and step 1.
3. [ ] Kit from bakery north's site. Waits for: step 2.

## Proposed shape, not decided

- Bread

## Open decisions

- [ ] Which offer?

## Existing material

- The contract with Bakery: 40 EUR.
`;
const TRIALS = `# 3D

**Goal:** sell bread.

## Starting point: Bakery

Secret.

## Experiments, proposed order

1. [ ] A loaf

## Result of the first experiment

![The BAKERY at dawn](../dawn.png)

Smooth.

## Open tests for it

1. [ ] A baker

## A result counts when

- it works
`;
let folder: string;
const write = (name: string, text: string) => writeFileSync(join(folder, name), text);
const notes = () => studioNotes(`${folder}\nBakery = the client\nBakery North = the first client\n`);
beforeEach(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-studio-'));
	mkdirSync(join(folder, 'docs'));
	write('docs/plan.md', PLAN);
	write('docs/3d-experiments.md', TRIALS);
	write('dawn.png', 'pixels');
});
afterEach(() => rmSync(folder, { recursive: true }));

test('only the named sections leave the Mac, and no client name', () => {
	const sent = studio(JSON.parse(JSON.stringify(notes())), '');
	const text = JSON.stringify(sent);
	expect(text).not.toMatch(/bakery|north|contract|Secret/i);
	expect(sent.next).toBe('Call the first client.');
	expect(sent.pictures.map(({ caption }) => caption)).toEqual(['The the client at dawn']);
	expect(sent.sections.result).toBe('Smooth.');
	expect(withoutNames('www.bakery-north.example', [['Bakery', 'client']])).toBe('www.client-north.example');
});

test('a step says what it waits for and what it holds up', () => {
	const steps = stepsOf(notes().sections.steps);
	expect(steps.map(({ number, done, holds }) => [number, done, holds])).toEqual([[1, true, [2]], [2, false, [3]], [3, false, []]]);
	expect(steps[1]!.text.map(({ text }) => text).join('')).toBe('Agreement with the first client.');
	expect(steps[1]!.waits.map(({ text }) => text).join('')).toBe('the landlord and step 1.');
	expect(steps[1]!.waits.find(({ href }) => href)).toMatchObject({ text: 'step 1', href: '/studio#step-1' });
});

test('a note that changed its headings, or a picture from elsewhere, stops the run', () => {
	write('docs/plan.md', PLAN.replace('## Open decisions', '## Questions'));
	expect(notes).toThrow('docs/plan.md has no heading "## Open decisions');
	write('docs/plan.md', PLAN);
	write('docs/3d-experiments.md', TRIALS.replace('../dawn.png', '/etc/hosts'));
	expect(notes).toThrow('not in the Studio folder');
	write('docs/3d-experiments.md', TRIALS.replace('../dawn.png', '../docs/plan.md'));
	expect(notes).toThrow('not a WebP');
});

test('the app takes no picture that a browser would run', () => {
	const sent = notes();
	expect(() => studio({ ...sent, pictures: [{ ...sent.pictures[0], type: 'image/svg+xml' }] }, '')).toThrow('is not a picture');
});
