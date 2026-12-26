import assert from 'node:assert/strict';
import { mkdtemp, mkdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const [karaoke = 'http://127.0.0.1:4174', directory] = process.argv.slice(2);
const modulePath = process.env.GATHERINGS_PLAYWRIGHT_MODULE || 'playwright';
const { chromium } = await import(isAbsolute(modulePath) ? pathToFileURL(modulePath).href : modulePath);
function loopbackOrigin(raw) {
	const url = new URL(raw);
	assert(url.protocol === 'http:' && ['127.0.0.1', '[::1]', 'localhost'].includes(url.hostname),
		'Smoke checks require a local HTTP preview');
	return url.origin;
}

const previews = [
	{ id: 'karaoke', origin: loopbackOrigin(karaoke), path: '/', heading: 'PowerPoint Karaoke' },
];
const output = directory ? resolve(directory) : await mkdtemp(join(tmpdir(), 'gatherings-browser-'));
await mkdir(output, { recursive: true });
const browser = await chromium.launch({ chromiumSandbox: true });

async function checkTheme(page, id) {
	const root = page.locator('html');
	const toggle = page.getByRole('button', { name: /^Theme:/ });
	assert.equal(await toggle.count(), 1, `${id}: duplicate theme controls`);

	const state = () => root.evaluate((element) => ({
		scheme: getComputedStyle(element).colorScheme,
		stored: localStorage.getItem('theme'),
		applied: element.dataset.theme ?? null
	}));
	assert.deepEqual(await state(), { scheme: 'light dark', stored: null, applied: null });

	await page.getByRole('button', { name: 'Theme: follows your device' }).click();
	await page.getByRole('button', { name: 'Theme: light' }).waitFor();
	assert.deepEqual(await state(), { scheme: 'light', stored: 'light', applied: 'light' });

	await toggle.click();
	await page.getByRole('button', { name: 'Theme: dark' }).waitFor();
	assert.deepEqual(await state(), { scheme: 'dark', stored: 'dark', applied: 'dark' });

	await page.reload();
	await page.getByRole('button', { name: 'Theme: dark' }).waitFor();
	assert.deepEqual(await state(), { scheme: 'dark', stored: 'dark', applied: 'dark' });

	await toggle.click();
	await page.getByRole('button', { name: 'Theme: follows your device' }).waitFor();
	assert.deepEqual(await state(), { scheme: 'light dark', stored: null, applied: null });
}
try {
	for (const { id, origin, path, heading } of previews) {
		for (const width of [320, 390, 1280]) {
			for (const colorScheme of width === 390 ? ['light', 'dark'] : ['light']) {
				const fresh = await browser.newContext({
					viewport: { width, height: 844 }, colorScheme, serviceWorkers: 'block'
				});
				try {
					const unexpected = [];
					await fresh.route('**/*', (route) => {
						if (new URL(route.request().url()).origin === origin) return route.continue();
						unexpected.push(new URL(route.request().url()).origin);
						return route.abort();
					});
					const page = await fresh.newPage();
					page.on('pageerror', (error) => unexpected.push(error.message));
					const response = await page.goto(origin + path);
					assert(response?.ok(), `${id}: preview returned HTTP ${response?.status()}`);
					if (id === 'karaoke') assert.equal(new URL(page.url()).pathname, '/login');
					await page.getByRole('heading', { name: heading, exact: true }).waitFor();
					await page.locator('input[type="password"]').waitFor();
					await page.evaluate(() => document.fonts.ready);
					const overflow = await page.evaluate(() =>
						document.documentElement.scrollWidth > document.documentElement.clientWidth);
					assert(!overflow, `${id}: horizontal overflow at ${width}px (${colorScheme})`);
					await page.screenshot({ path: join(output, `${id}-${width}-${colorScheme}.png`) });
					if (width === 390) await checkTheme(page, id, colorScheme);
					assert.deepEqual(unexpected, [], `${id}: page errors or off-origin requests`);
				} finally {
					await fresh.close();
				}
			}
		}
	}
	console.log(`PASS: built Karaoke login screen and theme controls. Screenshots: ${output}`);
} finally {
	await browser.close();
}
