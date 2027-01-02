import type { Handle, ServerInit } from '@sveltejs/kit/hooks';
import { building, dev } from '$app/env';
import { checkAccess } from '#lib/server/access.js';
import { getApp, startApp } from '#lib/server/app.js';
import { compress } from '#lib/server/compress.js';
import { trains } from '#lib/server/journeys/rail.js';
import { PICTURE_ROUTE } from '#lib/server/life/pictures.js';
import { MAP_FILE_ROUTE } from '#lib/server/maps/files.js';
import { ROOM_ROUTE, roomPolicy, SPLAT_ROUTE } from '#lib/server/rooms/policy.js';
import { mapSettings } from '#lib/server/settings/map.js';
import { MAP_ROUTE, mapPolicy } from '#lib/server/trips/google.js';
import { injectThemeBootstrap } from '#lib/ui/theme.js';

export const init: ServerInit = () => {
	if (building) return;
	startApp();
	trains.known();
};

// The build replaces `dev` with false and drops the variable. test/server.test.ts checks that it is gone.
const devLogin = dev ? process.env.SJEL_DEV_LOGIN : undefined;

const HEADERS = {
	'Cache-Control': 'private, no-store',
	'Cross-Origin-Opener-Policy': 'same-origin',
	'Cross-Origin-Resource-Policy': 'same-origin',
	'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
	'Referrer-Policy': 'same-origin',
	'X-Content-Type-Options': 'nosniff',
	'X-Frame-Options': 'DENY'
	// No Strict-Transport-Security: it would also force HTTPS on the other ports of the node.
};

export const handle: Handle = async ({ event, resolve }) => {
	const { pathname } = event.url;
	let response: Response;
	if (pathname === '/healthz') {
		response = await resolve(event);
	} else {
		const access = checkAccess(event.request, getApp().allowed, devLogin);
		if ('refused' in access) {
			response = pathname.startsWith('/api/')
				? Response.json({ error: access.refused }, { status: 403 })
				: new Response(`${access.refused}\n`, { status: 403 });
		} else {
			event.locals.login = access.login;
			response = await resolve(event, { transformPageChunk: injectThemeBootstrap });
		}
	}
	if (event.request.method !== 'GET')
		console.log(`${event.request.method} ${pathname} ${response.status}`);
	for (const [name, value] of Object.entries(HEADERS)) response.headers.set(name, value);
	// The ID is the hash of the picture, so the browser can keep it.
	if ((event.route.id === PICTURE_ROUTE || event.route.id === '/api/studio/pictures/[id]') && response.status === 200 && event.request.method === 'GET') response.headers.set('Cache-Control', 'private, max-age=31536000, immutable');
	if (event.route.id === '/gear/[id]/picture' && (response.status === 200 || response.status === 304) && event.request.method === 'GET') response.headers.set('Cache-Control', 'private, no-cache');
	if (event.route.id === MAP_FILE_ROUTE && response.ok) response.headers.set('Cache-Control', event.url.searchParams.has('v') ? 'private, max-age=31536000, immutable' : 'private, no-cache');
	if (event.route.id === SPLAT_ROUTE && response.ok && response.headers.get('ETag') === `"${event.url.searchParams.get('v')}"`) response.headers.set('Cache-Control', 'private, max-age=31536000, immutable');
	if (event.route.id === MAP_ROUTE && response.ok && mapSettings(getApp().db)) {
		const policy = response.headers.get('Content-Security-Policy');
		if (policy) response.headers.set('Content-Security-Policy', mapPolicy(policy));
		// Google checks the address of the site, and gets only that, never the path with the ID of the trip.
		response.headers.set('Referrer-Policy', 'strict-origin-when-cross-origin');
	}
	// A local copy of a film plays in the details of a record.
	if (event.route.id === '/explore' || event.route.id === '/explore/map') {
		const policy = response.headers.get('Content-Security-Policy');
		if (policy) response.headers.set('Content-Security-Policy', policy + '; media-src blob:');
	}
	if (event.route.id === ROOM_ROUTE) {
		const policy = response.headers.get('Content-Security-Policy');
		if (policy) response.headers.set('Content-Security-Policy', roomPolicy(policy));
	}
	return compress(event.request, response);
};
