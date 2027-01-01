import { expect, test } from 'bun:test';
import { compress } from './compress.js';

const asks = new Request('http://sjel/', { headers: { 'Accept-Encoding': 'gzip, br' } });
const html = (body: BodyInit, headers = {}) => new Response(body, { headers: { 'Content-Type': 'text/html', ...headers } });

test('a compressed answer has the same content', async () => {
	const text = 'Salt Coast '.repeat(20_000);
	const answer = compress(asks, html(text, { 'Content-Length': String(text.length) }));
	expect([answer.headers.get('content-encoding'), answer.headers.get('content-length')]).toEqual(['gzip', null]);
	const bytes = await answer.bytes();
	expect(bytes.length).toBeLessThan(text.length / 10);
	expect(new TextDecoder().decode(Bun.gunzipSync(bytes))).toBe(text);
});

test('the first part leaves before the last one exists', async () => {
	let finish!: () => void;
	const body = new ReadableStream({
		start(controller) {
			controller.enqueue(new TextEncoder().encode('first'));
			finish = () => {
				controller.enqueue(new TextEncoder().encode(' last'));
				controller.close();
			};
		}
	});
	const reader = compress(asks, html(body)).body!.pipeThrough(new DecompressionStream('gzip') as unknown as TransformStream<Uint8Array, Uint8Array>).getReader();
	const read = async () => new TextDecoder().decode((await reader.read()).value);
	expect(await read()).toBe('first');
	finish();
	expect(await read()).toBe(' last');
});

test('a reader that goes away stops the source', async () => {
	let stopped = false;
	const body = new ReadableStream({
		pull: (controller) => controller.enqueue(new Uint8Array(1024)),
		cancel: () => void (stopped = true)
	});
	const reader = compress(asks, html(body)).body!.getReader();
	await reader.read();
	await reader.cancel();
	await Bun.sleep(10);
	expect(stopped).toBe(true);
});

test('pictures, writes and clients without gzip get the answer as it is', () => {
	const picture = new Response('x', { headers: { 'Content-Type': 'image/png' } });
	expect(compress(asks, picture)).toBe(picture);
	const plain = html('x');
	expect(compress(new Request('http://sjel/'), plain)).toBe(plain);
	expect(compress(new Request('http://sjel/', { method: 'POST', headers: asks.headers }), plain)).toBe(plain);
});

test('geojson and svg answers are compressed', async () => {
	const text = '{"type":"FeatureCollection","features":[]}'.repeat(100);
	for (const type of ['application/geo+json', 'image/svg+xml']) {
		const answer = compress(asks, new Response(text, { headers: { 'Content-Type': type } }));
		expect(answer.headers.get('content-encoding')).toBe('gzip');
		expect(new TextDecoder().decode(Bun.gunzipSync(await answer.bytes()))).toBe(text);
	}
});
