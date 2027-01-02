// @ts-nocheck The browser tool is no dependency of the app, so its types are not here.
/**
 * The browser part of web/smoke. `playwright-cli run-code` runs it, so it is one function without imports.
 * It opens each page in each view with a fresh context and returns the problems as { path, view, problem }.
 */
async (page, { origin, pages, views, workers }) => {
	const TIMEOUT = 15_000;
	const browser = page.context().browser();
	const problems = [];

	async function check({ path, status }, { name, text, ...options }) {
		const report = (problem) => problems.push({ path, view: name, problem });
		// The service worker would load the whole app again for each context, and its requests cannot be stopped here.
		const errors = [];
		const context = await browser.newContext({ ...options, serviceWorkers: 'block' });
		try {
			await context.route('**/*', (route) => {
				const url = new URL(route.request().url());
				if (url.origin === origin) return route.continue();
				report(`asks another origin: ${url.origin}`);
				return route.abort();
			});
			const tab = await context.newPage();
			tab.setDefaultTimeout(TIMEOUT);
			tab.on('pageerror', (error) => report(`uncaught error: ${error.message}`));
			tab.on('console', (message) => {
				if (message.type() !== 'error') return;
				const text = message.text();
				// The browser also logs the status of the page itself, which is checked below.
				if (status >= 400 && message.location().url === origin + path && text.startsWith('Failed to load resource')) return;
				errors.push(text);
			});
			let response = await tab.goto(origin + path, { waitUntil: 'networkidle' });
			for (let before; (before = response.request().redirectedFrom()); ) response = await before.response();
			if (response.status() !== status) report(`status ${response.status()} instead of ${status}`);
			// It exists once the page runs its script.
			await tab.locator('#svelte-announcer').waitFor({ state: 'attached' });
			const { headings, wide } = await tab.evaluate(async (text) => {
				if (text) document.documentElement.style.fontSize = `${text * 100}%`;
				await document.fonts.ready;
				const { clientWidth, scrollWidth } = document.documentElement;
				const right = (element) => element.getBoundingClientRect().right;
				/** Not a fixed bar, which grows with the page, and not the content of a box that scrolls or clips by itself. */
				const isFree = (element) => {
					for (let box = element; box !== document.body; box = box.parentElement) {
						const { position, overflowX } = getComputedStyle(box);
						if (position === 'fixed' || (box !== element && overflowX !== 'visible')) return false;
					}
					return true;
				};
				const widest = () => [...document.body.querySelectorAll('*')].filter(isFree).reduce((a, b) => (right(b) > right(a) ? b : a));
				return {
					headings: [...document.querySelectorAll('h1, [role="heading"][aria-level="1"]')].filter((h) => h.checkVisibility()).length,
					wide: scrollWidth > clientWidth && `${scrollWidth} px in ${clientWidth} px, up to ${widest().cloneNode().outerHTML.slice(0, 120)}`
				};
			}, text);
			if (headings !== 1) report(`${headings} main headings instead of 1`);
			if (wide) report(`sideways overflow: ${wide}`);
		} catch (error) {
			report(`not checked: ${error.message.split('\n')[0]}`);
		} finally {
			for (const text of errors) report(`console error: ${text}`);
			await context.close();
		}
	}

	const jobs = pages.flatMap((one) => views.map((view) => [one, view]));
	const count = jobs.length;
	await Promise.all(
		Array.from({ length: workers }, async () => {
			for (let job; (job = jobs.shift()); ) await check(...job);
		})
	);
	return { count, problems };
}
