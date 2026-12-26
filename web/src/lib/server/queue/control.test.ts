import { afterAll, expect, test } from 'bun:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { RequestError } from '../body.js';
import { control, readCommand, type Command } from './control.js';

// A socket path has at most 104 characters on macOS.
const folder = mkdtempSync('/tmp/sjel-control-');
afterAll(() => rmSync(folder, { recursive: true }));
const command: Command = { id: 'a'.repeat(32), expected: 'queued', action: 'move-up' };
let count = 0;

/** Answers each connection with these parts. `null` closes the connection. */
async function ask(parts: (string | null)[], ms = 1000) {
	const seen: string[] = [];
	const path = join(folder, `${count++}.sock`);
	const server = Bun.listen({
		unix: path,
		socket: {
			async data(client, bytes) {
				seen.push(bytes.toString());
				for (const part of parts) {
					if (part === null) client.end();
					else client.write(part);
					await Bun.sleep(5);
				}
			}
		}
	});
	try {
		return { seen, ...(await control(command, path, ms)) };
	} finally {
		server.stop(true);
	}
}

test('an action is one JSON line, and its answer can come in parts', async () => {
	const { seen, status, body } = await ask(['{"ok":', 'true}\n']);
	expect(seen).toEqual([`${JSON.stringify({ version: 1, ...command })}\n`]);
	expect([status, body]).toEqual([200, { ok: true }]);
	expect((await ask(['{"ok":true}', null])).status).toBe(200);
});

test('a refusal keeps its reason', async () => {
	for (const error of ['changed', 'unavailable'])
		expect(await ask([`${JSON.stringify({ ok: false, error })}\n`])).toMatchObject({ status: 409, body: { error } });
	expect(await ask(['{"ok":false,"error":"invalid"}\n'])).toMatchObject({ status: 502, body: { error: 'failed' } });
});

test('a broken, empty, too long or missing answer is never a success', async () => {
	for (const parts of [['<html>\n'], [null], ['{}\n'], ['x'.repeat(5000)]])
		expect(await ask(parts)).toMatchObject({ status: 502, body: { error: 'failed' } });
	expect(await ask([], 50)).toMatchObject({ status: 504, body: { error: 'timeout' } });
	expect(await ask(['{', '"ok"'], 50)).toMatchObject({ status: 504, body: { error: 'timeout' } });
});

test('without a socket the actions are off', async () => {
	expect(await control(command, join(folder, 'missing.sock'))).toEqual({ status: 503, body: { error: 'off' } });
	const closed = join(folder, '0.sock');
	expect(await control(command, closed)).toEqual({ status: 503, body: { error: 'off' } });
});

test('only the three actions, a job ID and a known state pass', () => {
	expect(readCommand({ ...command, more: 1 })).toEqual(command);
	for (const bad of [
		{ action: 'delete' }, { action: undefined }, { id: 'A'.repeat(32) }, { id: 'a'.repeat(32) + '\n' }, { id: 7 },
		{ expected: 'paused' }, { expected: 'constructor' }
	])
		expect(() => readCommand({ ...command, ...bad })).toThrow(RequestError);
	for (const bad of [null, [], 'cancel']) expect(() => readCommand(bad)).toThrow(RequestError);
});
