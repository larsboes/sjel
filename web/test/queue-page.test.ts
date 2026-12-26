/** Renders the queue page from invented reports. Bun gets the Svelte compiler for this file only. */
import { plugin } from 'bun';
import { expect, test } from 'bun:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { compile } from 'svelte/compiler';
import { render } from 'svelte/server';
import type { Queue } from '../src/lib/queue/model.js';
import { readQueue } from '../src/lib/server/queue/live.js';
import { older, scenario } from './queue.js';

plugin({
	name: 'svelte',
	setup(build) {
		build.onLoad({ filter: /\.svelte$/ }, async ({ path }) => ({
			contents: compile(await Bun.file(path).text(), { filename: path, generate: 'server', runes: true }).js.code,
			loader: 'js'
		}));
	}
});
const { default: QueueView } = await import('../src/routes/queue/QueueView.svelte');

const now = 1_800_000_000;
function text(queue: Queue | null | undefined, lastContact: number | undefined) {
	const { body } = render(QueueView, { props: { queue, now, lastContact, send: async () => null, refresh: async () => {} } });
	return body
		.replace(/<!--.*?-->/gs, '')
		.replace(/<[^>]+>/g, ' ')
		.replace(/\s+/g, ' ');
}
async function page(name: string) {
	const folder = mkdtempSync(join(tmpdir(), 'queue-page-'));
	try {
		const [file, data] = name === 'older' ? ['queue.json', older(now)] : ['live.json', scenario(name, now)];
		writeFileSync(join(folder, file as string), JSON.stringify(data));
		const report = await readQueue(folder, () => now);
		return text(report && report.queue, report?.updatedAt);
	} finally {
		rmSync(folder, { recursive: true });
	}
}
const order = (all: string, ...parts: string[]) => {
	const found = parts.map((part) => all.indexOf(part));
	expect([parts, found.includes(-1)]).toEqual([parts, false]);
	expect(found).toEqual(found.toSorted((a, b) => a - b));
};

test('calm', async () => {
	const all = await page('calm');
	order(all, 'Live, 0 s ago', 'Nothing runs or waits.', 'Machines', 'node-a', 'On', '55 °C', '9.5 GB free', 'Finished (2)');
	expect(all).not.toMatch(/Running \d/);
});

test('busy', async () => {
	const all = await page('busy');
	order(all, '3 jobs run and 4 wait.', 'Machines', 'Load 91%', 'Running 3', 'about 18 min left', 'Waiting 4', 'node-b is busy', 'low on memory');
	expect(all).toContain('Move up');
	expect(all).not.toMatch(/Failed \d+ (?!min)/);
});

test('without estimates', async () => {
	const all = await page('no-estimates');
	order(all, 'Figures from 44 s ago', 'Running 2', 'for 1 h 14 min', 'Estimate None');
	expect(all).not.toMatch(/about|\+\d/);
});

test('a machine that does not answer has no figures', async () => {
	const all = await page('pc-off');
	order(all, 'First in line: node-b does not answer.', 'node-b', 'No answer', 'Waiting 2');
	expect(all.match(/GB free/g)).toHaveLength(1);
});

test('too warm, and reserved', async () => {
	order(await page('too-warm'), '79 °C', 'No new jobs: too warm', 'Waiting 1');
	expect(await page('reserved')).toContain('No new jobs: reserved for minecraft 2026-12-27 19:00 to 23:30');
});

test('failed jobs stand above the machines and the running jobs, until a retry passes', async () => {
	order(await page('failed'), '2 jobs failed.', 'Failed 2', 'own/data-kit', 'Retry', 'Machines', 'Finished (2)');
	const retried = await page('retried');
	order(retried, 'Failed 1', 'Machines', 'Running 1');
	expect(retried).not.toContain('Retry');
	const repaired = await page('repaired');
	expect(repaired).not.toMatch(/Failed \d+ (?!min)/);
	expect(repaired).toContain('Finished (4)');
});

test('old data never looks live or idle', async () => {
	const all = await page('stale');
	order(all, 'No live data.', 'Last contact 3 min ago.');
	expect(all).not.toMatch(/Live,|Nothing runs|Machines|Running|GB|°C|Cancel/);
	expect(text(null, undefined)).not.toContain('Last contact');
	expect(text(undefined, undefined)).toContain('Checking…');
});

test('only the older file', async () => {
	const all = await page('older');
	order(all, '1 job runs and 1 waits.', 'Running 1', 'own/room-capture', 'Waiting 1', 'Waiting for node-b', 'Finished (1)');
	expect(all).not.toMatch(/Machines|°C|GB|Cancel|Move up/);
});
