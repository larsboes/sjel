/**
 * Keeps the current trip readable without a network. It stores the files of the app, the offline page and one
 * JSON answer. Every other answer comes from the server, and a write never waits here for a connection.
 */
import { version } from '$app/env';
import { immutable } from '$app/manifest';
import { self } from '$app/service-worker';
import { COPY_PATH, decodeCopy, OFFLINE_PAGE } from '../lib/trips/offline.js';

/** A new version of the app starts with its own cache and drops the old one. */
const CACHE = `sjel-${version}`;
const files = new Set(immutable.map(({ path }) => new URL(path, self.location.origin).pathname));
const TIMEOUT = 8000;
/** Bytes of one file. Only the 3D view of a room has larger ones, and it needs the server anyway. */
const LARGEST = 400_000;

async function store(path: string, response?: Response): Promise<void> {
	response ??= await fetch(path, { cache: 'no-store' });
	if (!response.ok || response.redirected) throw new Error(`${path} answered ${response.status}`);
	if (path === COPY_PATH && !decodeCopy(await response.clone().json())) throw new Error('Unsupported offline trip format.');
	await (await caches.open(CACHE)).put(path, response);
}
/** Everything but the trip. After lost access it is missing, and the next good answer brings it back. */
async function storeApp(): Promise<void> {
	const cache = await caches.open(CACHE);
	await Promise.all(
		[...files].map(async (path) => {
			const response = await fetch(path);
			if (!response.ok) throw new Error(`${path} answered ${response.status}`);
			// The server does not tell the size of a large file, so the reading stops when it is too much.
			const parts: Uint8Array<ArrayBuffer>[] = [];
			const reader = response.body!.getReader();
			for (let size = 0, part = await reader.read(); !part.done; part = await reader.read()) {
				size += part.value.byteLength;
				if (size > LARGEST) return reader.cancel();
				parts.push(part.value);
			}
			await cache.put(path, new Response(new Blob(parts), { headers: { 'Content-Type': response.headers.get('Content-Type') ?? '' } }));
		})
	);
	await store(OFFLINE_PAGE);
}
async function drop(keep?: string): Promise<void> {
	await Promise.all((await caches.keys()).filter((key) => key !== keep).map((key) => caches.delete(key)));
}

self.addEventListener('install', (event) => {
	event.waitUntil(
		(async () => {
			await Promise.all([storeApp(), store(COPY_PATH)]);
			await self.skipWaiting();
		})()
	);
});
self.addEventListener('activate', (event) => {
	event.waitUntil(drop(CACHE).then(() => self.clients.claim()));
});

/** The answer of the server, or null when it cannot be reached. The proxy answers 502 to 504 for a stopped app. */
async function reach(request: Request): Promise<Response | null> {
	const controller = new AbortController();
	// Only the wait for the answer has a limit. A slow connection may take longer for the content.
	const timer = setTimeout(() => controller.abort(), TIMEOUT);
	try {
		const response = await fetch(request, { signal: controller.signal });
		// This device or this login lost its access, so the trip leaves the device.
		if (response.status === 403) await drop();
		return [502, 503, 504].includes(response.status) ? null : response;
	} catch {
		return null;
	} finally {
		clearTimeout(timer);
	}
}

async function open(request: Request, path: string): Promise<Response> {
	const response = await reach(request);
	if (response) return response;
	const page = await caches.match(OFFLINE_PAGE);
	if (!page) return new Response('No connection to Sjel, and this device has no offline copy.\n', { status: 503 });
	return path === OFFLINE_PAGE ? page : Response.redirect(OFFLINE_PAGE);
}
/** A link inside the app asks for data instead of a page. This answer sends it to the offline page. */
async function openData(request: Request): Promise<Response> {
	const response = await reach(request);
	if (response) return response;
	return Response.json({ type: 'redirect', location: OFFLINE_PAGE });
}
async function refresh(request: Request): Promise<Response> {
	const response = await reach(request);
	if (response?.ok) {
		if (!(await caches.match(OFFLINE_PAGE))) await storeApp();
		// A mismatched release or a full cache must not take the live response away.
		await store(COPY_PATH, response.clone()).catch(() => {});
	}
	return response ?? Response.error();
}

self.addEventListener('fetch', (event) => {
	const { request } = event;
	const { origin, pathname } = new URL(request.url);
	if (request.method !== 'GET' || origin !== self.location.origin) return;
	if (files.has(pathname)) event.respondWith(caches.match(pathname).then((found) => found ?? fetch(request)));
	else if (request.mode === 'navigate') event.respondWith(open(request, pathname));
	else if (pathname.endsWith('/__data.json')) event.respondWith(openData(request));
	else if (pathname === COPY_PATH) event.respondWith(refresh(request));
});
