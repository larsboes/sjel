// Web Crypto only: the Workers runtime has no Node `crypto` unless nodejs_compat is on.
//
// Shared by every app in this repo. A session cookie is `<expiry ms>.<HMAC of "<label>:<expiry>">`,
// keyed with the app's own secret, so changing that secret logs out every session. The label
// keeps one app's cookie from being accepted by another app that shares a key by accident.

const encoder = new TextEncoder();

export function toHex(bytes: ArrayBuffer | Uint8Array): string {
	return Array.from(new Uint8Array(bytes), (b) => b.toString(16).padStart(2, '0')).join('');
}

export function toBase64Url(bytes: Uint8Array): string {
	return btoa(String.fromCharCode(...bytes))
		.replace(/\+/g, '-')
		.replace(/\//g, '_')
		.replace(/=+$/, '');
}

/** A new access token: 128 random bits, base64url, 22 characters. */
export function newToken(): string {
	return toBase64Url(crypto.getRandomValues(new Uint8Array(16)));
}

/** A token has exactly the shape newToken() makes. Checked before any database lookup. */
export function isTokenShape(token: string): boolean {
	return /^[A-Za-z0-9_-]{22}$/.test(token);
}

/** The value stored in a `token_hash` column. A copy of the database holds no working link. */
export async function hashToken(token: string): Promise<string> {
	return toHex(await crypto.subtle.digest('SHA-256', encoder.encode(token)));
}

/** Compare two secrets without leaking where they differ. Hashing first equalizes the lengths. */
export async function safeEqual(a: string, b: string): Promise<boolean> {
	const [x, y] = await Promise.all([
		crypto.subtle.digest('SHA-256', encoder.encode(a)),
		crypto.subtle.digest('SHA-256', encoder.encode(b))
	]);
	const xs = new Uint8Array(x);
	const ys = new Uint8Array(y);
	let diff = 0;
	for (let i = 0; i < xs.length; i++) diff |= xs[i] ^ ys[i];
	return diff === 0;
}

async function hmac(key: string, message: string): Promise<string> {
	const k = await crypto.subtle.importKey(
		'raw',
		encoder.encode(key),
		{ name: 'HMAC', hash: 'SHA-256' },
		false,
		['sign']
	);
	return toHex(await crypto.subtle.sign('HMAC', k, encoder.encode(message)));
}

export async function signSession(
	secret: string,
	expiresAt: number,
	label = 'admin'
): Promise<string> {
	return `${expiresAt}.${await hmac(secret, `${label}:${expiresAt}`)}`;
}

export async function verifySession(
	secret: string,
	cookie: string | undefined,
	now = Date.now(),
	label = 'admin'
): Promise<boolean> {
	if (!cookie) return false;
	const [exp, sig] = cookie.split('.');
	const expiresAt = Number(exp);
	if (!sig || !Number.isSafeInteger(expiresAt) || expiresAt <= now) return false;
	return safeEqual(sig, await hmac(secret, `${label}:${expiresAt}`));
}
