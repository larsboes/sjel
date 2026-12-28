import { expect, test } from 'bun:test';
import { createHash } from 'node:crypto';
import { screen } from '../src/lib/screens/screen.js';

const page = await Bun.file(new URL('../src/lib/screens/map.html', import.meta.url)).text();

test('a screen allows only its own script and needs nothing else', () => {
	const { page: sent, response } = screen(page);
	const script = /<script>([\s\S]*?)<\/script>/.exec(sent)![1]!;
	const hash = createHash('sha256').update(script).digest('base64');
	expect(response().headers.get('Content-Security-Policy')).toContain(`script-src 'sha256-${hash}'`);
	expect(sent.indexOf('Content-Security-Policy')).toBeLessThan(sent.indexOf('<script>'));
	expect(sent).not.toMatch(/<(?:script|img|link)[^>]*\s(?:src|href)=|url\(|@import/);
	expect(script).not.toMatch(/innerHTML|insertAdjacentHTML|document\.write/);
	expect(() => screen('<p>No script</p>')).toThrow();
});
