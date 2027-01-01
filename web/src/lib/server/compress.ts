import { pipeline, Readable } from 'node:stream';
import type { ReadableStream as NodeStream } from 'node:stream/web';
import { constants, createGzip } from 'node:zlib';

/**
 * Tailscale Serve does not compress, and the phone often has a slow connection. Each part of the answer leaves at once,
 * so a page that streams shows its first part before the last one is ready.
 */
export function compress(request: Request, response: Response): Response {
	const type = response.headers.get('content-type') ?? '';
	if (
		request.method !== 'GET' ||
		!response.body ||
		!/^(text\/|application\/(json|geo\+json)|image\/svg\+xml)/.test(type) ||
		type.startsWith('text/event-stream') ||
		!request.headers.get('accept-encoding')?.includes('gzip')
	)
		return response;
	const { status, headers } = response;
	headers.set('Content-Encoding', 'gzip');
	headers.append('Vary', 'Accept-Encoding');
	headers.delete('Content-Length');
	const zip = createGzip({ flush: constants.Z_SYNC_FLUSH });
	// A failure or a reader that goes away ends both sides. The connection reports it, so there is nothing to add here.
	pipeline(Readable.fromWeb(response.body as unknown as NodeStream), zip, () => {});
	return new Response(Readable.toWeb(zip) as unknown as ReadableStream, { status, headers });
}
