/** Talks to the search service in `rail/service.py` on its Unix socket. */
import { list, object, ShapeError, text, type Of, type Shape } from '../shape.js';
import { readSearch, type Result } from './view.js';

/** The service answers within 23 seconds, also when the timetable provider hangs. */
const SEARCH_MS = 26_000;
const STATION_MS = 9_000;
/** A service that hangs counts as unavailable after this time. */
const HEALTH_MS = 500;
export const MAX_SEARCH_BYTES = 4096;
const MAX_ANSWER_BYTES = 1024 * 1024;

/** `code` tells the page what to say. No message holds a station or a time. */
export type Failure = { error: string; field?: string };
export type Answer<T> = { status: 200; body: T } | { status: number; body: Failure };

const stations = object({ stations: list(object({ id: text, name: text })) });
export type Station = Of<typeof stations>['stations'][number];

async function call<T>(path: string, body: unknown, ms: number, shape: Shape<T>, socket?: string): Promise<Answer<T>> {
	if (!socket) return { status: 503, body: { error: 'unavailable' } };
	try {
		const response = await fetch(`http://rail${path}`, {
			unix: socket,
			signal: AbortSignal.timeout(ms),
			redirect: 'error',
			...(body !== undefined && {
				method: 'POST',
				headers: { 'Content-Type': 'application/json' },
				body: JSON.stringify(body)
			})
		});
		if (Number(response.headers.get('content-length')) > MAX_ANSWER_BYTES) throw new ShapeError('Too large.');
		const answer: unknown = await response.json();
		if (response.ok) return { status: 200, body: shape(answer, '') };
		const { error, field } = answer as { error?: unknown; field?: unknown };
		if (typeof error !== 'string') throw new ShapeError('No error code.');
		return { status: response.status, body: typeof field === 'string' ? { error, field } : { error } };
	} catch (error) {
		if (error instanceof DOMException && error.name === 'TimeoutError')
			return { status: 504, body: { error: 'timeout' } };
		if (error instanceof ShapeError || error instanceof SyntaxError)
			return { status: 502, body: { error: 'provider' } };
		return { status: 503, body: { error: 'unavailable' } };
	}
}

const socketPath = () => process.env.SJEL_RAIL_SOCKET;

export const search = (body: unknown, socket = socketPath()): Promise<Answer<Result>> =>
	call('/v1/search', body, SEARCH_MS, readSearch, socket);

export const findStations = (body: unknown, socket = socketPath()): Promise<Answer<{ stations: Station[] }>> =>
	call('/v1/stations', body, STATION_MS, stations, socket);

export async function isAvailable(socket = socketPath()): Promise<boolean> {
	return (await call('/healthz', undefined, HEALTH_MS, object({ status: text }), socket)).status === 200;
}

/**
 * The last answer about the search. Each page asks, so nobody waits here: an answer older than `maxAge` is replaced in the
 * background, and the next page sees the new one.
 */
export class Availability {
	#available = false;
	#checkedAt = -Infinity;
	#running: Promise<boolean> | undefined;
	#ask: () => Promise<boolean>;
	#maxAge: number;

	constructor(ask: () => Promise<boolean>, maxAge = 15_000) {
		this.#ask = ask;
		this.#maxAge = maxAge;
	}

	known(): boolean {
		if (performance.now() - this.#checkedAt > this.#maxAge) void this.check();
		return this.#available;
	}

	/** Waits for a new answer. Calls at the same time share one. */
	check(): Promise<boolean> {
		return (this.#running ??= this.#ask().then((available) => {
			this.#available = available;
			this.#checkedAt = performance.now();
			this.#running = undefined;
			return available;
		}));
	}
}
export const trains = new Availability(isAvailable);
