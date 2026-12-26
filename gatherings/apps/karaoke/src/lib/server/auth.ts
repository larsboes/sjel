import { env } from 'cloudflare:workers';
import { safeEqual, signSession, verifySession } from '@workers/security';

/**
 * One shared password for the whole library. The cookie is a signed expiry, so the password
 * itself never travels again after login, and changing it logs every device out.
 *
 * KARAOKE_KEY is a Worker secret: `npx wrangler secret put KARAOKE_KEY`. It signs the cookie,
 * so it must be long enough not to be brute-forced from a cookie someone already holds.
 */

export const SESSION_COOKIE = 'karaoke_pass';
const LABEL = 'karaoke';
const SESSION_DAYS = 30;
export const MIN_KEY_LENGTH = 12;

export function passwordSecret(): string | null {
	const key = env.KARAOKE_KEY;
	return key && key.length >= MIN_KEY_LENGTH ? key : null;
}

export function checkPassword(given: string): Promise<boolean> {
	const key = passwordSecret();
	return key ? safeEqual(given, key) : Promise.resolve(false);
}

export function isAuthed(cookie: string | undefined): Promise<boolean> {
	const key = passwordSecret();
	return key ? verifySession(key, cookie, Date.now(), LABEL) : Promise.resolve(false);
}

export async function newSessionCookie(): Promise<{ value: string; maxAge: number }> {
	const key = passwordSecret();
	if (!key) throw new Error('KARAOKE_KEY is missing or shorter than 12 characters');
	const maxAge = SESSION_DAYS * 24 * 60 * 60;
	return { value: await signSession(key, Date.now() + maxAge * 1000, LABEL), maxAge };
}
