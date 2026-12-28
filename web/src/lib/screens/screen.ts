/** A screen for the native apps: one HTML file that needs no other file. README.md#screens-in-the-apps */
import { createHash } from 'node:crypto';

/** The apps keep the file without its headers, so the policy also stands in the page. It allows only the script that came with it. */
export function screen(html: string) {
	const script = /<script>([\s\S]*?)<\/script>/.exec(html)?.[1];
	if (!script) throw new Error('A screen needs one inline script.');
	const hash = createHash('sha256').update(script).digest('base64');
	const policy = `default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-${hash}'; connect-src 'self'; base-uri 'none'; form-action 'none'`;
	const page = html.replace('<meta charset="utf-8">', `<meta charset="utf-8">\n<meta http-equiv="Content-Security-Policy" content="${policy}">`);
	return {
		page,
		response: () =>
			new Response(page, {
				headers: { 'Content-Type': 'text/html; charset=utf-8', 'Content-Security-Policy': `${policy}; frame-ancestors 'none'` }
			})
	};
}
