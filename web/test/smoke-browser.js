// @ts-nocheck The browser tool is no dependency of the app, so its types are not here.
/**
 * The browser part of web/smoke. `playwright-cli run-code` runs it, so it is one function without imports.
 * It opens each page in each view with a fresh context and returns the problems as { path, view, problem }.
 */
async (page, { origin, pages, views, workers }) => {
	const TIMEOUT = 15_000;
	// SvelteKit's announcer hides itself with a style attribute, and the content security policy blocks it. app.css hides
	// it instead (`#svelte-announcer`). Only this exact message may appear. The hash is the one of that attribute, so
	// another inline style still fails, and so does a policy that differs from the header of the page.
	const announcerStyle = (policy) =>
		`Applying inline style violates the following Content Security Policy directive '${policy}'. Either the 'unsafe-inline' keyword, a hash ('sha256-S8qMpvofolR8Mpjy4kQvEm7m1q8clzU4dfDH0AmvZjo='), or a nonce ('nonce-...') is required to enable inline execution. Note that hashes do not apply to event handlers, style attributes and javascript: navigations unless the 'unsafe-hashes' keyword is present. The action has been blocked.`;
	const browser = page.context().browser();
	const problems = [];

	async function check({ path, status }, { name, ...options }) {
		const report = (problem) => problems.push({ path, view: name, problem });
		// The service worker would load the whole app again for each context, and its requests cannot be stopped here.
		const errors = [];
		let known;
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
			const policy = (response.headers()['content-security-policy'] ?? '').split(';').map((part) => part.trim());
			known = announcerStyle(policy.find((part) => part.startsWith('style-src ')));
			for (let before; (before = response.request().redirectedFrom()); ) response = await before.response();
			if (response.status() !== status) report(`status ${response.status()} instead of ${status}`);
			// It exists once the page runs its script.
			await tab.locator('#svelte-announcer').waitFor({ state: 'attached' });
			const { headings, wide } = await tab.evaluate(async () => {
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
			});
			if (headings !== 1) report(`${headings} main headings instead of 1`);
			if (wide) report(`sideways overflow: ${wide}`);
		} catch (error) {
			report(`not checked: ${error.message.split('\n')[0]}`);
		} finally {
			for (const text of errors) if (text !== known) report(`console error: ${text}`);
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
