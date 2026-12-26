import { describe, expect, it } from 'vitest';
import {
	hashToken,
	isTokenShape,
	newToken,
	safeEqual,
	signSession,
	toBase64Url,
	toHex,
	verifySession
} from './index';

describe('guest tokens', () => {
	it('are 22 url-safe characters and unique', () => {
		const tokens = new Set(Array.from({ length: 1000 }, newToken));
		expect(tokens.size).toBe(1000);
		for (const t of tokens) expect(isTokenShape(t)).toBe(true);
	});

	it('hash the same way every time, and differently per token', async () => {
		const t = newToken();
		expect(await hashToken(t)).toBe(await hashToken(t));
		expect(await hashToken(t)).not.toBe(await hashToken(newToken()));
		expect(await hashToken(t)).toMatch(/^[0-9a-f]{64}$/);
	});

	it('reject anything that is not token-shaped', () => {
		for (const bad of ['', 'short', 'a'.repeat(23), 'a'.repeat(21) + '/', "x' OR 1=1 --xxxxxxxxxx"])
			expect(isTokenShape(bad)).toBe(false);
	});
});

describe('safeEqual', () => {
	it('matches only equal strings, of any length', async () => {
		expect(await safeEqual('secret', 'secret')).toBe(true);
		expect(await safeEqual('secret', 'secreT')).toBe(false);
		expect(await safeEqual('secret', 'secret-longer')).toBe(false);
	});
});

describe('session cookies', () => {
	const key = 'k'.repeat(32);
	const soon = Date.now() + 60_000;

	it('round-trip, and reject a cookie signed with another key', async () => {
		const cookie = await signSession(key, soon);
		expect(await verifySession(key, cookie)).toBe(true);
		expect(await verifySession('k'.repeat(31) + 'x', cookie)).toBe(false);
	});

	it('reject an expired, malformed or absent cookie', async () => {
		expect(await verifySession(key, await signSession(key, Date.now() - 1))).toBe(false);
		for (const bad of [undefined, '', 'nonsense', '123', `${soon}.`, `.sig`])
			expect(await verifySession(key, bad)).toBe(false);
	});

	it('do not travel between labels under the same secret', async () => {
		const cookie = await signSession(key, soon, 'guest');
		expect(await verifySession(key, cookie, Date.now(), 'admin')).toBe(false);
		expect(await verifySession(key, cookie, Date.now(), 'guest')).toBe(true);
	});
});

describe('encoding helpers', () => {
	it('produce url-safe base64 with no padding', () => {
		expect(toBase64Url(new Uint8Array([0xfb, 0xff, 0x3e]))).toBe('-_8-');
	});
	it('hex-encode bytes', () => {
		expect(toHex(new Uint8Array([0, 15, 255]))).toBe('000fff');
	});
});
