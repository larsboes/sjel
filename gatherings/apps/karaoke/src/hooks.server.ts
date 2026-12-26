import { error, redirect } from '@sveltejs/kit';
import type { Handle } from '@sveltejs/kit/hooks';
import { injectThemeBootstrap } from '@workers/ui/theme.js';
import { SESSION_COOKIE, isAuthed, passwordSecret } from '#lib/server/auth.js';

/**
 * Everything in this app sits behind the shared password. Two exceptions:
 *
 * - `/login` has to be reachable, or nobody can log in.
 * - `/s/*` is the checked door for slide images and PDFs. It answers 401 instead of redirecting,
 *   because a redirect would render the login page inside an `<img>`.
 *
 * Static files under `/media/*` are listed in `run_worker_first`, so this hook sees them too and
 * the route table answers 404: the images are only reachable through `/s/*`.
 */
export const handle: Handle = async ({ event, resolve }) => {
	const { pathname, search } = event.url;
	const configured = Boolean(passwordSecret());

	event.locals.authed = configured && (await isAuthed(event.cookies.get(SESSION_COOKIE)));

	if (!event.locals.authed && pathname !== '/login') {
		if (pathname.startsWith('/s/')) error(401, 'Locked');
		redirect(303, `/login?next=${encodeURIComponent(pathname + search)}`);
	}

	const response = await resolve(event, { transformPageChunk: injectThemeBootstrap });
	const h = response.headers;
	h.set('Referrer-Policy', 'same-origin');
	h.set('X-Robots-Tag', 'noindex, nofollow');
	h.set('X-Content-Type-Options', 'nosniff');
	h.set('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
	h.set('Strict-Transport-Security', 'max-age=31536000; includeSubDomains; preload');
	if (!h.has('Cache-Control')) h.set('Cache-Control', 'private, no-store');
	return response;
};
