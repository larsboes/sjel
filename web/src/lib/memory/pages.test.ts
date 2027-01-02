import { beforeEach, expect, test } from 'bun:test';
import { COPIED } from './copies.js';
import { MAX_AGE, PageMemory } from './pages.js';

const origin = 'http://sjel';
type Server = (url: URL, init?: RequestInit) => Response | Promise<Response>;
const nodes = (data: unknown, uses: object = {}) =>
	new Response(`${JSON.stringify({ type: 'data', nodes: [null, { type: 'data', data, uses }] })}\n`);
const page = (path: string) => new URL(path, origin);
const ask = (memory: PageMemory, path: string, mask = '01') => {
	const url = page(path);
	url.pathname = `${url.pathname.replace(/\/$/, '')}/__data.json`;
	url.searchParams.set('x-sveltekit-invalidated', mask);
	return memory.fetch(url.href);
};
const text = async (answer: Response | Promise<Response>) => JSON.stringify(JSON.parse(await (await answer).text()).nodes.at(-1).data);

let asked: string[];
let answer: Server;
let time: number;
let denied: number;
let memory: PageMemory;
beforeEach(() => {
	Object.assign(globalThis, { location: new URL(origin) });
	asked = [];
	time = denied = 0;
	let version = 0;
	answer = () => nodes(++version);
	const network = async (input: RequestInfo | URL, init?: RequestInit) => {
		const url = new URL(String(input), origin);
		asked.push(`${init?.method ?? 'GET'} ${url.pathname}`);
		return answer(url, init);
	};
	memory = new PageMemory(network, () => denied++, () => time);
});
const show = (path: string, apply = async () => {}) => memory.arrived(page(path), apply);
/** Opens Gear, then Home, so that Gear has a copy. */
async function visit() {
	await ask(memory, '/gear');
	await show('/gear');
	await ask(memory, '/');
	await show('/');
}

test('going back shows the last content at once, and then the new one', async () => {
	await visit();
	expect(asked).toHaveLength(2);
	expect(await text(ask(memory, '/gear'))).toBe('1');
	expect(asked).toHaveLength(2);
	let applied = '';
	expect(await show('/gear', async () => void (applied = await text(ask(memory, '/gear', '11'))))).toBe(true);
	expect([applied, asked.length]).toEqual(['3', 3]);
	// A refresh of the page itself always asks the server.
	expect(await text(ask(memory, '/gear', '11'))).toBe('4');
});

test('an answer without a difference does not draw the page again', async () => {
	answer = () => nodes('same');
	await visit();
	await ask(memory, '/gear');
	let applied = 0;
	await show('/gear', async () => void applied++);
	expect([applied, asked.length]).toEqual([0, 3]);
});

test('a page that never reads the address has one copy for every filter', async () => {
	await visit();
	expect(await text(ask(memory, '/gear?q=lamp'))).toBe('1');
	answer = (url) => nodes(url.search.includes('b') ? 'b' : 'a', { search_params: ['q'] });
	await ask(memory, '/tools?q=a');
	await show('/tools?q=a');
	expect(await text(ask(memory, '/tools?q=b'))).toBe('"b"');
});

test('a write drops the copies', async () => {
	await visit();
	await memory.fetch('/api/records/items', { method: 'PATCH' });
	expect(await text(ask(memory, '/gear'))).not.toBe('1');
	// A search for trains changes nothing, so it keeps them.
	const { length } = asked;
	await show('/gear');
	await memory.fetch('/api/journeys', { method: 'POST' });
	await ask(memory, '/');
	await show('/');
	await ask(memory, '/gear');
	expect(asked.slice(length)).toEqual(['POST /api/journeys', 'GET /__data.json']);
});

test('an answer from before a write never reaches the page', async () => {
	const old = Promise.withResolvers<Response>();
	const write = Promise.withResolvers<Response>();
	let reads = 0;
	answer = (_, init) => (init?.method ? write.promise : reads++ ? nodes('new') : old.promise);
	const refresh = ask(memory, '/gear', '11');
	const saving = memory.fetch('/api/records/items/a', { method: 'PATCH' });
	old.resolve(nodes('old'));
	await Bun.sleep(1);
	// It waits for the write, because the server could still answer with the old value.
	expect(reads).toBe(1);
	write.resolve(Response.json({}));
	await saving;
	expect(await text(refresh)).toBe('"new"');
});

test('a refused login or device clears every copy', async () => {
	await visit();
	answer = () => new Response('no', { status: 403 });
	await memory.fetch('/api/today');
	expect(denied).toBe(1);
	expect((await ask(memory, '/gear')).status).toBe(403);
});

test('a refusal behind a copy reaches the page', async () => {
	await visit();
	await ask(memory, '/gear');
	answer = () => new Response('no', { status: 403 });
	let status = 0;
	await show('/gear', async () => void ({ status } = await ask(memory, '/gear', '11')));
	expect(status).toBe(403);
});

test('without a connection the copy stays, and the caller learns it', async () => {
	await visit();
	const lost: Server[] = [
		() => Promise.reject(new TypeError('offline')),
		() => new Response('', { status: 502 }),
		// The answer of the service worker.
		() => Response.json({ type: 'redirect', location: '/trips/offline' }),
		() => Response.json({ type: 'redirect', location: '/life/offline#a' })
	];
	for (const server of lost) {
		answer = server;
		expect(await text(ask(memory, '/gear'))).toBe('1');
		expect(await show('/gear', () => Promise.reject(new Error('not now')))).toBe(false);
		await show('/');
	}
});

test('a copy gets too old', async () => {
	await visit();
	time = MAX_AGE;
	expect(await text(ask(memory, '/gear'))).toBe('3');
});

test('leaving a page without a copy loads one', async () => {
	await show('/');
	memory.leave(page('/'));
	await Bun.sleep(1);
	memory.leave(page('/'));
	expect(asked).toEqual(['GET /__data.json']);
	await ask(memory, '/gear');
	await show('/gear');
	expect(await text(ask(memory, '/'))).toBe('1');
});

test('a copy of the service worker counts as no connection, until the server answers', async () => {
	answer = () => {
		const response = nodes('old');
		response.headers.set(COPIED, '500');
		return response;
	};
	await ask(memory, '/atlas');
	expect([await show('/atlas'), memory.loadedAt]).toEqual([false, 500]);
	// It is not kept, so the next visit asks again.
	answer = () => nodes('new');
	await ask(memory, '/');
	await show('/');
	expect(await text(ask(memory, '/atlas'))).toBe('"new"');
	expect(await show('/atlas')).toBe(true);
	// The page that opens can be a copy itself.
	expect(await new PageMemory(async () => nodes('x'), undefined, undefined, 700).arrived(page('/atlas'), async () => {})).toBe(false);
});
