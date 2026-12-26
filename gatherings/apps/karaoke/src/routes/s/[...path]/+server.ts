import { error } from '@sveltejs/kit';
import { env } from 'cloudflare:workers';
import type { RequestEvent } from './$types';

/**
 * The only way to a slide image or a deck PDF.
 *
 * The files are built into `.media/` and copied to `/media/…` in the asset directory after
 * `vite build`. They are deliberately *not* in `static/`: SvelteKit's adapter serves everything
 * there before a hook runs, so `static/` could not be behind the password. `/media/*` is listed
 * in `run_worker_first`, so the asset layer never answers it directly.
 *
 * In `vite dev` there is no asset binding and nothing has been copied yet, so the same file is
 * read from disk.
 */
export async function GET({ params, request, locals, setHeaders }: RequestEvent) {
	if (!locals.authed) error(401, 'Locked');

	const path = params.path ?? '';
	if (!/^[a-z0-9-]+\/(?:[a-z0-9-]+\.(?:webp|pdf|pptx))$/.test(path)) error(404, 'Not found');

	const assets = (env as { ASSETS?: Fetcher }).ASSETS;

	if (assets) {
		const upstream = await assets.fetch(new Request(new URL(`/media/decks/${path}`, request.url)));
		if (!upstream.ok) error(404, 'Not found');
		setHeaders({
			'Content-Type': upstream.headers.get('Content-Type') ?? 'application/octet-stream',
			// The browser may keep it for a day; the network in between may not.
			'Cache-Control': 'private, max-age=86400'
		});
		return new Response(upstream.body, { status: 200 });
	}

	// Dev only: the file sits in `.media/decks`, and `@vite-ignore` keeps this out of the bundle.
	const { readFile } = await import(/* @vite-ignore */ 'node:fs/promises');
	const file = new URL(`../../../../.media/decks/${path}`, import.meta.url);
	const body = await readFile(file).catch(() => null);
	if (!body) error(404, 'Not found');
	setHeaders({
		'Content-Type': path.endsWith('.webp') ? 'image/webp' : 'application/pdf',
		'Cache-Control': 'private, max-age=86400'
	});
	return new Response(body, { status: 200 });
}
