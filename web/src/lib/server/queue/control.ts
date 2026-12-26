/** Sends one action to the control socket of the job broker: one JSON line out, one back. */
import { connect } from 'node:net';
import { ACTIONS, type Action, type Problem } from '#lib/queue/model.js';
import { RequestError } from '../body.js';
import { flag, object, optional, ShapeError, text } from '../shape.js';
import { isState } from './dispatch.js';

const TIMEOUT_MS = 3000;
const MAX_ANSWER_BYTES = 1024;
export const MAX_ACTION_BYTES = 1024;

export type Command = { id: string; expected: string; action: Action };
export type Outcome = { status: number; body: { ok: true } | { error: Problem } };

const command = object({ id: text, expected: text, action: text });
const answer = object({ ok: flag, error: optional(text, '') });

/** Takes only the three actions, a job ID and a state that the app knows. No message repeats a value. */
export function readCommand(value: unknown): Command {
	try {
		const { id, expected, action } = command(value, '');
		const known = ACTIONS.find((one) => one === action);
		if (known && /^[a-f0-9]{32}$/.test(id) && isState(expected)) return { id, expected, action: known };
	} catch (error) {
		if (!(error instanceof ShapeError)) throw error;
	}
	throw new RequestError(422, 'This is not an action for a job.');
}

const failure = (status: number, error: Problem): Outcome => ({ status, body: { error } });

function exchange(socket: string, line: string, ms: number): Promise<string> {
	return new Promise((resolve, reject) => {
		const connection = connect({ path: socket });
		const chunks: Buffer[] = [];
		let size = 0;
		const finish = (settle: () => void) => {
			clearTimeout(timer);
			connection.destroy();
			settle();
		};
		// One limit for everything, so an answer that drips cannot hold the request.
		const timer = setTimeout(() => finish(() => reject(new DOMException('No answer.', 'TimeoutError'))), ms);
		const done = () => finish(() => resolve(Buffer.concat(chunks).toString().split('\n')[0]!));
		connection.on('connect', () => connection.write(line));
		connection.on('data', (chunk: Buffer) => {
			chunks.push(chunk);
			size += chunk.length;
			if (size > MAX_ANSWER_BYTES) finish(() => reject(new ShapeError('Too large.')));
			else if (chunk.includes(10)) done();
		});
		connection.on('end', done);
		connection.on('error', (error) => finish(() => reject(error)));
	});
}

export async function control(
	{ id, expected, action }: Command,
	socket = process.env.SJEL_QUEUE_CONTROL || '/run/dispatch-control/control.sock',
	ms = TIMEOUT_MS
): Promise<Outcome> {
	try {
		const line = await exchange(socket, `${JSON.stringify({ version: 1, id, expected, action })}\n`, ms);
		const { ok, error } = answer(JSON.parse(line), '');
		if (ok) return { status: 200, body: { ok: true } };
		return error === 'changed' || error === 'unavailable' ? failure(409, error) : failure(502, 'failed');
	} catch (error) {
		if (error instanceof DOMException) return failure(504, 'timeout');
		// The broker was there, but nobody knows what it did.
		if (error instanceof ShapeError || error instanceof SyntaxError) return failure(502, 'failed');
		return failure(503, 'off');
	}
}
