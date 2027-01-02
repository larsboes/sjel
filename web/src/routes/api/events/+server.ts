import { subscribeEvents } from '#lib/server/events.js';
import type { RequestHandler } from './$types.js';

/** Bun ends a connection that is silent for 10 seconds. */
const KEEPALIVE_MS = 8_000;

/**
 * Authenticated Server-Sent Events stream for topic-only invalidations (`records`, `snapshot`, `trips`, `explore`).
 * Never emits record contents or personal values.
 */
export const GET: RequestHandler = ({ request }) => {
	const encoder = new TextEncoder();
	let cleanup: (() => void) | undefined;

	const stream = new ReadableStream<Uint8Array>({
		start(controller) {
			const send = (chunk: string) => {
				try {
					controller.enqueue(encoder.encode(chunk));
				} catch {
					cleanup?.();
				}
			};
			const unsubscribe = subscribeEvents((event) => {
				send(`data: ${JSON.stringify(event)}\n\n`);
			});
			const timer = setInterval(() => send(': keepalive\n\n'), KEEPALIVE_MS);
			const stop = () => {
				clearInterval(timer);
				unsubscribe();
				request.signal.removeEventListener('abort', stop);
				try {
					controller.close();
				} catch {
					// Already closed.
				}
			};
			cleanup = stop;
			request.signal.addEventListener('abort', stop, { once: true });
			send(': connected\n\n');
		},
		cancel() {
			cleanup?.();
		}
	});

	return new Response(stream, {
		headers: {
			'Content-Type': 'text/event-stream; charset=utf-8',
			'Cache-Control': 'private, no-store',
			Connection: 'keep-alive'
		}
	});
};
