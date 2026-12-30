import { afterAll, beforeAll, expect, test } from 'bun:test';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { baseMaps, mapFile } from './files.js';

let folder: string;
beforeAll(() => {
	folder = mkdtempSync(join(tmpdir(), 'sjel-maps-'));
	writeFileSync(join(folder, 'world.pmtiles'), '0123456789');
	writeFileSync(join(folder, '.europe.pmtiles.Xy12'), 'part of an upload');
	writeFileSync(join(folder, 'secret.txt'), 'no');
});
afterAll(() => rmSync(folder, { recursive: true }));
const ask = (range?: string, more: Record<string, string> = {}, name = 'world.pmtiles') => mapFile(folder, name, new Request('http://x/', { headers: { ...(range ? { Range: range } : {}), ...more } }));

test('only finished base maps are listed, and no folder is no map', () => {
	expect(baseMaps(folder).map(({ name, bytes }) => [name, bytes])).toEqual([['world.pmtiles', 10]]);
	expect(baseMaps(join(folder, 'none'))).toEqual([]);
});
test('a range gives exactly these bytes', async () => {
	for (const [range, body, header] of [['bytes=0-3', '0123', '0-3'], ['bytes=8-', '89', '8-9'], ['bytes=-3', '789', '7-9'], ['bytes=5-99', '56789', '5-9']] as const) {
		const answer = ask(range);
		expect(answer.status).toBe(206);
		expect(answer.headers.get('Content-Range')).toBe(`bytes ${header}/10`);
		expect(await answer.text()).toBe(body);
	}
});
test('a range outside the file is refused, and a wrong one is ignored', async () => {
	expect(ask('bytes=10-12').status).toBe(416);
	expect(ask('bytes=10-12').headers.get('Content-Range')).toBe('bytes */10');
	for (const range of [undefined, 'bytes=5-2', 'bytes=-', 'lines=1-2', 'bytes=0-1,3-4']) {
		const answer = ask(range);
		expect(answer.status).toBe(200);
		expect(await answer.text()).toBe('0123456789');
	}
});
test('a part of an older file is never mixed with the new one', () => {
	const tag = ask().headers.get('ETag')!;
	expect(ask('bytes=0-3', { 'If-Range': tag }).status).toBe(206);
	expect(ask('bytes=0-3', { 'If-Range': '"old"' }).status).toBe(200);
});
test('no other file can be read', () => {
	for (const name of ['secret.txt', '../world.pmtiles', '.europe.pmtiles.Xy12', 'none.pmtiles', 'WORLD.pmtiles']) expect(ask(undefined, {}, name).status).toBe(404);
});
