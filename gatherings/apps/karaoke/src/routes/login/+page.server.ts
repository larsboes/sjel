import { fail, redirect } from '@sveltejs/kit';
import { env } from 'cloudflare:workers';
import { safeNext } from '#lib/paths.js';
import { SESSION_COOKIE, checkPassword, newSessionCookie, passwordSecret } from '#lib/server/auth.js';
import type { Actions, PageServerLoad } from './$types';

export const load: PageServerLoad = ({ url }) => ({
	next: safeNext(url.searchParams.get('next')),
	configured: Boolean(passwordSecret())
});

export const actions: Actions = {
	default: async ({ request, cookies, getClientAddress }) => {
		if (!passwordSecret())
			return fail(503, { message: 'Kein Passwort gesetzt. Einmal `npx wrangler secret put KARAOKE_KEY` ausführen.' });

		const { success } = await env.LOGIN_LIMITER.limit({ key: `karaoke:${getClientAddress()}` });
		if (!success) return fail(429, { message: 'Zu viele Versuche. Eine Minute warten.' });

		const form = await request.formData();
		if (!(await checkPassword(String(form.get('password') ?? ''))))
			return fail(401, { message: 'Falsches Passwort.' });

		const { value, maxAge } = await newSessionCookie();
		cookies.set(SESSION_COOKIE, value, {
			path: '/',
			httpOnly: true,
			secure: true,
			sameSite: 'strict',
			maxAge
		});
		redirect(303, safeNext(String(form.get('next') ?? '/')));
	}
};
