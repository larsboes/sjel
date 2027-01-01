/**
 * Keeps the current trip and the open goals readable without a network. It stores the files of the app, two offline
 * pages, their two JSON answers and the small pictures of the goals. Every other answer comes from the server, and a write never waits here for a connection.
 */
import { version } from '$app/env';
import { immutable } from '$app/manifest';
import { self } from '$app/service-worker';
import { decodeLife, LIFE_COPY, LIFE_PAGE, picturesOf } from '../lib/life/offline.js';
import { COPY_PATH, decodeCopy, OFFLINE_PAGE } from '../lib/trips/offline.js';

/** A new version of the app starts with its own cache and drops the old one. */
const OWN = 'sjel-';
const CACHE = OWN + version;
/** Goal pictures are content-addressed, so they stay across releases and still clear on lost access (403). */
const PICTURES_CACHE = OWN + 'pictures';
const files = new Set(immutable.map(({ path }) => new URL(path, self.location.origin).pathname));
const TIMEOUT = 8000;
const DATA = '/__data.json';
const PICTURES = '/api/life/pictures/';
/** Bytes of one file. Only the 3D view of a room has larger ones, and it needs the server anyway. */
const LARGEST = 400_000;
const APP_CONCURRENCY = 6;
const PICTURE_CONCURRENCY = 4;

/** The answers with personal data, each with the check that it must pass. */
const copies: Record<string, (value: unknown) => unknown> = { [COPY_PATH]: decodeCopy, [LIFE_COPY]: decodeLife };

async function runLimit<T>(items: T[], limit: number, work: (item: T) => Promise<void>): Promise<void> {
	let next = 0;
	const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
		while (next < items.length) {
			const item = items[next++]!;
			await work(item);
		}
	});
	await Promise.all(workers);
}

async function store(path: string, response?: Response): Promise<void> {
	response ??= await fetch(path, { cache: 'no-store' });
	if (!response.ok || response.redirected) throw new Error(`${path} answered ${response.status}`);
	if (copies[path] && !copies[path](await response.clone().json())) throw new Error(`Unsupported format of ${path}.`);
	await (await caches.open(CACHE)).put(path, response);
}
async function wantedPictures(): Promise<Set<string>> {
	const cache = await caches.open(CACHE);
	const copy = decodeLife(await (await cache.match(LIFE_COPY))?.json());
	return new Set(copy ? picturesOf(copy) : []);
}
/** The small pictures of the goals in the copy, and no others. An ID always means the same picture. */
async function storePictures(): Promise<void> {
	const cache = await caches.open(PICTURES_CACHE);
	const wanted = await wantedPictures();
	const held = new Set((await cache.keys()).map(({ url }) => new URL(url)).filter(({ pathname }) => pathname.startsWith(PICTURES)).map(({ pathname, search }) => pathname + search));
	await Promise.all([...held].filter((path) => !wanted.has(path)).map((path) => cache.delete(path)));
	const missing = [...wanted].filter((path) => !held.has(path));
	if (!missing.length) return;
	let refused = false;
	const fetched: [string, Response][] = [];
	await runLimit(missing, PICTURE_CONCURRENCY, async (path) => {
		if (refused) return;
		const response = await fetch(path).catch(() => null);
		if (response?.status === 403) {
			refused = true;
			await drop();
			return;
		}
		if (response?.ok) fetched.push([path, response]);
	});
	if (refused || !fetched.length) return;
	// Re-check once so a newer copy or lost access does not leave a removed goal's picture behind.
	const current = await wantedPictures();
	await Promise.all(fetched.filter(([path]) => current.has(path)).map(([path, response]) => cache.put(path, response)));
}
/** Everything but the copies. Reuses unchanged immutable files from prior caches. */
async function storeApp(): Promise<void> {
	const cache = await caches.open(CACHE);
	const priorNames = (await caches.keys()).filter((key) => key.startsWith(OWN) && key !== CACHE && key !== PICTURES_CACHE);
	const priorCaches = await Promise.all(priorNames.map((key) => caches.open(key)));
	await runLimit([...files], APP_CONCURRENCY, async (path) => {
		for (const prior of priorCaches) {
			const hit = await prior.match(path);
			if (hit) {
				await cache.put(path, hit.clone());
				return;
			}
		}
		const response = await fetch(path);
		if (!response.ok) throw new Error(`${path} answered ${response.status}`);
		// Skip oversized files before reading their body when the header reports the size.
		const declared = Number(response.headers.get('Content-Length'));
		if (declared > LARGEST) {
			await response.body?.cancel();
			return;
		}
		// The server may omit Content-Length on compressed answers, so stop reading once past the limit.
		const parts: Uint8Array<ArrayBuffer>[] = [];
		const reader = response.body!.getReader();
		for (let size = 0, part = await reader.read(); !part.done; part = await reader.read()) {
			size += part.value.byteLength;
			if (size > LARGEST) return reader.cancel();
			parts.push(part.value);
		}
		await cache.put(path, new Response(new Blob(parts), { headers: { 'Content-Type': response.headers.get('Content-Type') ?? '' } }));
	});
	await Promise.all([store(OFFLINE_PAGE), store(LIFE_PAGE)]);
}
/** Only the caches of this worker. The map keeps its public tiles in another one, over releases (`PARTS` in explore/map/parts.ts). */
async function drop(keep: string[] = []): Promise<void> {
	await Promise.all((await caches.keys()).filter((key) => key.startsWith(OWN) && !keep.includes(key)).map((key) => caches.delete(key)));
}

self.addEventListener('install', (event) => {
	event.waitUntil(
		(async () => {
			await Promise.all([storeApp(), store(COPY_PATH), store(LIFE_COPY)]);
			// A missing picture only leaves its place empty.
			await storePictures().catch(() => {});
			await self.skipWaiting();
		})()
	);
});
self.addEventListener('activate', (event) => {
	event.waitUntil(drop([CACHE, PICTURES_CACHE]).then(() => self.clients.claim()));
});

/** The answer of the server, or null when it cannot be reached. The proxy answers 502 to 504 for a stopped app. */
async function reach(request: Request): Promise<Response | null> {
	const controller = new AbortController();
	// Only the wait for the answer has a limit. A slow connection may take longer for the content.
	const timer = setTimeout(() => controller.abort(), TIMEOUT);
	try {
		const response = await fetch(request, { signal: controller.signal });
		// This device or this login lost its access, so the copies leave the device.
		if (response.status === 403) await drop();
		return [502, 503, 504].includes(response.status) ? null : response;
	} catch {
		return null;
	} finally {
		clearTimeout(timer);
	}
}

/** The page with the copy for an address. A goal opens in it. */
function offlinePage(path: string): string {
	if (!/^\/life(\/|$)/.test(path)) return OFFLINE_PAGE;
	const goal = /^\/life\/goals\/([^/]+)/.exec(path)?.[1];
	return goal ? `${LIFE_PAGE}#${goal}` : LIFE_PAGE;
}

async function open(request: Request, path: string): Promise<Response> {
	const response = await reach(request);
	if (response) return response;
	const target = offlinePage(path);
	const page = await caches.match(target.split('#')[0]!);
	if (!page) return new Response('No connection to Sjel, and this device has no offline copy.\n', { status: 503 });
	return path === OFFLINE_PAGE || path === LIFE_PAGE ? page : Response.redirect(target);
}
/** A link inside the app asks for data instead of a page. This answer sends it to the offline page. */
async function openData(request: Request, path: string): Promise<Response> {
	const response = await reach(request);
	if (response) return response;
	return Response.json({ type: 'redirect', location: offlinePage(path) });
}
async function refresh(request: Request, path: string): Promise<Response> {
	const response = await reach(request);
	if (response?.ok) {
		if (!(await caches.match(OFFLINE_PAGE))) await storeApp();
		// A mismatched release or a full cache must not take the live response away.
		await store(path, response.clone()).catch(() => {});
	}
	return response ?? Response.error();
}

self.addEventListener('fetch', (event) => {
	const { request } = event;
	const { origin, pathname, search } = new URL(request.url);
	if (request.method !== 'GET' || origin !== self.location.origin) return;
	if (files.has(pathname)) event.respondWith(caches.match(pathname).then((found) => found ?? fetch(request)));
	else if (request.mode === 'navigate') event.respondWith(open(request, pathname));
	else if (pathname.endsWith(DATA)) event.respondWith(openData(request, pathname.slice(0, -DATA.length)));
	else if (pathname === COPY_PATH) event.respondWith(refresh(request, pathname));
	else if (pathname === LIFE_COPY) {
		const answer = refresh(request, pathname);
		event.respondWith(answer);
		// The page does not wait for the pictures.
		event.waitUntil(answer.then(storePictures).catch(() => {}));
	} else if (pathname.startsWith(PICTURES)) event.respondWith(caches.open(PICTURES_CACHE).then((c) => c.match(pathname + search)).then((found) => found ?? fetch(request)));
});
