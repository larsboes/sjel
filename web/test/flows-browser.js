// @ts-nocheck The browser tool is no dependency of the app, so its types are not here.
/**
 * The work of a person in the app, for web/smoke. `playwright-cli run-code` runs it, so it is one function without imports.
 * Each flow has a fresh phone context, changes something, loads the page again and looks for the change.
 * It returns the problems as { path, view, problem }, where `path` is the name of the flow.
 */
async (page, { origin, trip, engine, workers, filter }) => {
	const TIMEOUT = 10_000;
	const browser = page.context().browser();
	const problems = [];
	/** Google answers with this stand-in: a map that keeps its markers in the page, and a route of 1 km for each leg. */
	const google = `(() => {
		class LatLngBounds { extend() {} }
		class Map { constructor(box) { this.box = box; } fitBounds() {} setCenter() {} setZoom() {} panTo() {} }
		class AdvancedMarkerElement extends HTMLElement {
			#map = null;
			constructor({ map, title, content }) { super(); this.title = title; this.append(content); this.map = map; }
			get map() { return this.#map; }
			set map(map) { this.#map = map; map ? map.box.append(this) : this.remove(); }
		}
		customElements.define('gmp-advanced-marker', AdvancedMarkerElement);
		const Route = { computeRoutes: async ({ intermediates }) => ({ routes: [{ legs: Array.from({ length: intermediates.length + 1 }, () => ({ durationMillis: 600000, distanceMeters: 1000 })), createPolylines: () => [] }] }) };
		const parts = { core: { LatLngBounds }, maps: { Map }, marker: { AdvancedMarkerElement }, places: {}, routes: { Route } };
		window.google = { maps: { importLibrary: async (name) => parts[name] } };
		window.sjelMapReady();
	})()`;

	const is = (what, found, expected) => {
		if (found !== expected) throw new Error(`${what}: ${JSON.stringify(found)} instead of ${JSON.stringify(expected)}`);
	};
	/** Two minutes in another app. The page loads its data again when the owner comes back. */
	const away = async (tab, path) => {
		const reloaded = tab.waitForResponse((response) => response.url().includes(`${path}/__data.json`));
		await tab.evaluate(() => {
			let hidden = true;
			Object.defineProperty(document, 'hidden', { configurable: true, get: () => hidden });
			document.dispatchEvent(new Event('visibilitychange'));
			const now = Date.now;
			Date.now = () => now() + 120_000;
			hidden = false;
			document.dispatchEvent(new Event('visibilitychange'));
		});
		await reloaded;
		await tab.waitForTimeout(300);
	};
	/** A change from another device, which this page did not make. */
	const elsewhere = async (tab, kind, id, values) => {
		const { revision } = await (await tab.request.get(`${origin}/api/records/${kind}/${id}`)).json();
		const answer = await tab.request.patch(`${origin}/api/records/${kind}/${id}`, { headers: { 'X-Sjel': '1' }, data: { revision, values } });
		is(`another device changes ${kind}`, answer.status(), 200);
	};
	const flows = {
		async 'save links to Reading, compare a tool and undo a graph edit'(tab) {
			const button = (name) => tab.getByRole('button', { name, exact: true });
			const row = tab.locator('main li').filter({ hasText: 'example/alpha' });
			await tab.goto(origin + '/reading', { waitUntil: 'networkidle' });
			if (await button('Add links').isVisible()) await button('Add links').click();
			await tab.getByLabel('Paste links, one per line').fill('https://arxiv.org/abs/2502.12345\nhttps://github.com/Example/ALPHA.git');
			await button('Save 2 links').click();
			await row.getByText('Repository matches example/alpha', { exact: false }).waitFor();
			await row.getByText('Alpha/UI lists Beta', { exact: false }).waitFor();
			await row.getByText('2 security findings').waitFor();
			await button('Connect to Alpha/UI').click();
			await button('Disconnect').waitFor();
			await tab.getByRole('link', { name: 'Show in graph' }).click();
			await button('Remove link to Alpha/UI').click();
			await tab.getByText('Link removed', { exact: true }).waitFor();
			await button('Undo').click();
			await button('Remove link to Alpha/UI').waitFor();
			await tab.goto(origin + '/map?at=technology%3AAlpha%2FUI', { waitUntil: 'networkidle' });
			await tab.getByText('Same repository').waitFor();
			await tab.getByRole('link', { name: 'example/alpha', exact: true }).click();
			await button('Disconnect').waitFor();
			await tab.getByText('Title and reason', { exact: false }).click();
			const reason = tab.getByRole('textbox', { name: 'Reason', exact: true });
			await reason.fill('Compare on a small example');
			await tab.evaluate(() => document.dispatchEvent(new Event('sjel-reading-saved')));
			await button('Update link').click();
			await row.getByRole('status').filter({ hasText: 'Saved.' }).waitFor();
			await tab.goto(origin + '/reading', { waitUntil: 'networkidle' });
			await row.getByText('Compare on a small example').waitFor();
			await row.getByText('Connected · Alpha/UI', { exact: false }).waitFor();
			await row.getByRole('button', { name: 'Dismiss' }).click();
			await row.waitFor({ state: 'hidden' });
			await button('Undo').click();
			await row.waitFor();
			await button('Add links').click();
			await tab.getByLabel('Paste links, one per line').fill('https://github.com/example/alpha/');
			await button('Save again').click();
			await tab.getByText('1 already in Reading', { exact: false }).waitFor();
			is('One repository', await row.count(), 1);
		},
		async 'keep a bookmark from its own group in Reading'(tab) {
			const row = tab.locator('main li').filter({ hasText: 'Knots that hold' });
			const group = (name) => tab.locator('main summary').filter({ hasText: name });
			await tab.goto(origin + '/reading', { waitUntil: 'networkidle' });
			is('A closed group shows no row', await row.count(), 0);
			await group('Bookmarks').click();
			await row.waitFor();
			await tab.getByLabel('Search links and tools').fill('paper boat');
			await tab.getByRole('link', { name: 'Fold a paper boat' }).waitFor();
			await tab.getByLabel('Search links and tools').fill('');
			await tab.getByRole('link', { name: 'Fold a paper boat' }).waitFor({ state: 'hidden' });
			await row.getByRole('button', { name: 'Details' }).click();
			await tab.getByText('Keep this link to compare it', { exact: false }).waitFor();
			await row.getByRole('button', { name: 'Keep', exact: true }).click();
			await row.waitFor({ state: 'hidden' });
			await tab.getByLabel('Show').selectOption('kept');
			await row.getByRole('button', { name: 'Compare' }).waitFor();
		},
		async 'add an application for a goal and send it'(tab) {
			await tab.goto(origin + '/applications', { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'New application' }).click();
			const form = tab.getByRole('dialog');
			await form.getByLabel('Name').fill('Night sailing course');
			await form.getByLabel('Deadline').fill('2099-05-01');
			await form.getByLabel('Goal').selectOption({ label: 'Cross the high route in summer' });
			await form.getByRole('button', { name: 'Save' }).click();
			await tab.waitForURL(/applications\/[0-9a-f-]{36}$/);
			await tab.locator('main dl.panel').getByText('Cross the high route in summer').waitFor();
			await tab.getByRole('button', { name: 'Edit' }).click();
			await form.getByLabel('State').selectOption('submitted');
			await form.getByRole('button', { name: 'Save' }).click();
			await tab.locator('main dl.panel').getByText('submitted', { exact: true }).waitFor();
			await tab.goto(origin + '/applications?filter=-', { waitUntil: 'networkidle' });
			is('A sent application is not open', await tab.getByRole('link', { name: 'Night sailing course' }).count(), 0);
		},
		async 'draw work hours, copy them, change one date and take it back'(tab) {
			const day = (name) => tab.locator('main li', { has: tab.getByRole('button', { name, exact: true }) });
			const line = (name) => day(name).locator('p').first().innerText();
			await tab.goto(origin + '/calendar/hours', { waitUntil: 'networkidle' });
			const row = day('Saturday');
			await row.scrollIntoViewIfNeeded();
			const bar = await row.getByTestId('bar').boundingBox();
			// The bar shows 18 hours from 06:00. This is a stroke from 09:00 to 12:00.
			const x = (hour) => bar.x + (bar.width * (hour - 6)) / 18;
			await tab.mouse.move(x(9.1), bar.y + 20);
			await tab.mouse.down();
			await tab.mouse.move(x(11.9), bar.y + 20, { steps: 5 });
			await tab.mouse.up();
			await row.getByText('Work 09:00 – 12:00').waitFor();
			await row.getByRole('button', { name: 'Saturday', exact: true }).click();
			await tab.getByRole('button', { name: 'Copy to every day' }).click();
			await tab.getByText('copied to every day').waitFor();
			await tab.reload({ waitUntil: 'networkidle' });
			is('Sunday after the copy', await line('Sunday'), await line('Saturday'));

			// The date field opens the week of the chosen day.
			await tab.goto(origin + '/calendar/hours?date=2031-05-15&week=2031-01-06', { waitUntil: 'networkidle' });
			await tab.getByRole('heading', { name: '12' }).filter({ hasText: 'May' }).first().waitFor();
			await tab.getByRole('navigation', { name: 'Week' }).getByRole('link', { name: 'Next week' }).click();
			const sunday = tab.locator('main li', { has: tab.getByTestId('bar') }).last();
			await sunday.getByRole('button').first().click();
			await sunday.getByRole('button', { name: 'Day off' }).click();
			await sunday.getByText('Only this day').waitFor();
			is('the work of the day off', (await sunday.locator('p').first().innerText()).includes('Work'), false);
			await sunday.getByRole('button', { name: 'Back to usual' }).click();
			await sunday.getByText('Work 09:00 – 12:00').waitFor();
		},
		async 'keep typed hours over a break'(tab) {
			// A date with hours of its own, because another flow changes every usual day at the same time.
			await tab.goto(`${origin}/calendar/hours?week=2031-02-03`, { waitUntil: 'networkidle' });
			const open = tab.getByRole('button', { name: /^Friday/ });
			const friday = tab.locator('main li', { has: open });
			await open.click();
			await friday.getByRole('button', { name: 'Day off' }).click();
			await friday.getByText('Only this day').waitFor();
			await friday.getByRole('button', { name: 'Add a time' }).click();
			const from = friday.getByLabel('From').last();
			await from.fill('05:15');
			await away(tab, '/calendar/hours');
			is('typed time', await from.inputValue(), '05:15');
		},
		async 'move a task from Home, and see what another device adds'(tab) {
			await tab.goto(origin, { waitUntil: 'networkidle' });
			const row = tab.locator('.tasks li').filter({ has: tab.getByRole('checkbox') }).first();
			const name = (await row.getByRole('link').first().innerText()).trim();
			await row.getByRole('button', { name: `Change ${name}` }).tap();
			await tab.getByRole('dialog').getByRole('button', { name: 'Tomorrow' }).tap();
			await tab.getByText(`“${name}”.`).waitFor();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			// A tick is saved at once. It must not stop the page from following the other devices.
			const tick = tab.getByRole('checkbox', { name: /^Finish / }).first();
			await tick.click();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await tab.request.post(`${origin}/api/records/tasks`, { headers: { 'X-Sjel': '1' }, data: { id: '77777777-7777-4777-8777-777777777777', name: 'Added by the phone', values: { priority: 'now' }, text: '' } });
			await tab.getByRole('link', { name: 'Added by the phone' }).waitFor();
		},
		async 'search the ideas and the finished tasks, and make what is missing'(tab) {
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			const box = tab.getByRole('searchbox', { name: 'Search tasks' });
			await box.fill('shelf that folds');
			await tab.getByText('No open task matches.').waitFor();
			await tab.getByRole('link', { name: 'A shelf that folds away' }).waitFor();
			await box.fill('Unheard of errand');
			await tab.getByText('Nothing matches.').waitFor();
			await tab.getByRole('button', { name: 'New task “Unheard of errand”' }).tap();
			is('the words are the name', await tab.getByRole('dialog').getByLabel('Name', { exact: true }).inputValue(), 'Unheard of errand');
			await tab.getByRole('dialog').getByRole('button', { name: 'Cancel' }).tap();
			await tab.goto(origin, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'Search', exact: true }).first().click();
			await tab.getByRole('combobox').fill('Unheard of errand');
			await tab.getByText('Nothing matches “Unheard of errand”.').waitFor();
			await tab.getByRole('combobox').press('Enter');
			const form = tab.getByRole('dialog', { name: 'New task' });
			is('also from the search of the app', await form.getByLabel('Name', { exact: true }).inputValue(), 'Unheard of errand');
		},
		async 'change a task on its page, with its goal and its link'(tab) {
			const write = (method, path, data) => tab.request[method](`${origin}/api/records/${path}`, { headers: { 'X-Sjel': '1' }, data });
			const [goal, first, second] = ['a', 'b', 'c'].map((n) => `88888888-0000-4000-8000-00000000000${n}`);
			is('a goal', (await write('post', 'goals', { id: goal, name: 'Invented garden', values: {}, text: '' })).status(), 200);
			is('a first step', (await write('post', 'tasks', { id: first, name: 'Draw the beds', values: { goal, priority: 'now', status: 'doing' }, text: '' })).status(), 200);
			is('a second step', (await write('post', 'tasks', { id: second, name: 'Order the seeds', values: { goal, url: 'https://www.seeds.example/list' }, text: '' })).status(), 200);

			await tab.goto(`${origin}/life/goals/${goal}`, { waitUntil: 'networkidle' });
			const steps = () => tab.locator('#goal-steps li a').allInnerTexts().then((all) => all.join());
			is('the order before', await steps(), 'Draw the beds,Order the seeds');
			await saved(tab, () => tab.getByRole('button', { name: 'Make “Order the seeds” the next step' }).tap());
			await tab.getByText('Next: “Order the seeds”. It is in progress now.').waitFor();
			await tab.getByRole('button', { name: 'Make “Draw the beds” the next step' }).waitFor();
			is('the order after', await steps(), 'Order the seeds,Draw the beds');
			await saved(tab, () => tab.getByRole('button', { name: 'Undo' }).tap());
			await tab.getByRole('button', { name: 'Make “Order the seeds” the next step' }).waitFor();
			is('undo brings both back', await steps(), 'Draw the beds,Order the seeds');

			await tab.getByRole('link', { name: 'Order the seeds' }).tap();
			await tab.getByRole('heading', { level: 1, name: 'Order the seeds' }).waitFor();
			await tab.getByRole('link', { name: 'Invented garden' }).first().waitFor();
			is('the link', await tab.getByRole('link', { name: 'seeds.example' }).getAttribute('href'), 'https://www.seeds.example/list');
			await tab.getByRole('button', { name: 'Change…' }).tap();
			await saved(tab, () => tab.getByRole('dialog').getByRole('button', { name: 'In a week' }).tap());
			await tab.getByText(/^Due 20/).waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo' }).tap());
			await tab.getByText(/^Due 20/).waitFor({ state: 'detached' });
		},
		async 'find a recipe by ingredient, change its steps and undo'(tab) {
			await tab.goto(origin + '/recipes', { waitUntil: 'networkidle' });
			const search = tab.getByRole('searchbox', { name: 'Search recipes' });
			await search.fill('pepper');
			await tab.getByText('Nothing matches.', { exact: false }).waitFor();
			await search.fill('hot water');
			await tab.getByRole('link', { name: 'Mint tea' }).tap();
			await tab.getByRole('heading', { name: 'Ingredients' }).waitFor();
			await tab.getByRole('link', { name: 'kitchen.example' }).waitFor();
			await tab.locator('strong', { hasText: 'five minutes' }).waitFor();
			await tab.getByRole('button', { name: 'Edit', exact: true }).tap();
			const form = tab.getByRole('dialog');
			await form.getByLabel('Steps').fill('Let it cool.');
			await saved(tab, () => form.getByRole('button', { name: 'Save' }).tap());
			await tab.getByText('Let it cool.', { exact: true }).waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo' }).tap());
			await tab.locator('strong', { hasText: 'five minutes' }).waitFor();
		},
		async 'judge an event and save a place for a trip on their pages'(tab) {
			const write = (path, data) => tab.request.post(`${origin}/api/${path}`, { headers: { 'X-Sjel': '1' }, data });
			const [event, place] = ['d', 'e'].map((n) => `88888888-0000-4000-8000-00000000000${n}`);
			is('an event', (await write('records/events', { id: event, name: 'Invented concert', values: { coordinates: '51.5, -0.12' }, text: '' })).status(), 200);
			await tab.goto(`${origin}/events/${event}`, { waitUntil: 'networkidle' });
			is('no raw position', await tab.locator('dt', { hasText: 'Position' }).count(), 0);
			const go = tab.getByRole('button', { name: 'Go', exact: true });
			await saved(tab, () => go.tap());
			await tab.locator('button[aria-pressed="true"]', { hasText: 'Go' }).waitFor();
			await saved(tab, () => go.tap());
			await tab.locator('button[aria-pressed="false"]', { hasText: 'Go' }).waitFor();

			is('a place', (await write('records/places', { id: place, name: 'Invented pier', values: {}, text: '' })).status(), 200);
			const made = await write('trips', { title: 'Invented weekend', start: '2031-09-01', end: '2031-09-03', timezone: 'Europe/Berlin', currency: 'EUR' });
			is('a trip', made.status(), 200);
			const { id } = await made.json();
			await tab.goto(`${origin}/places/${place}`, { waitUntil: 'networkidle' });
			await tab.getByLabel('Trip', { exact: true }).selectOption(id);
			await saved(tab, () => tab.getByRole('button', { name: 'Save', exact: true }).tap());
			const remove = tab.getByRole('button', { name: 'Remove from “Invented weekend”' });
			await remove.waitFor();
			await saved(tab, () => remove.tap());
			await remove.waitFor({ state: 'detached' });
			await saved(tab, () => tab.getByRole('button', { name: 'Undo' }).tap());
			await remove.waitFor();
		},
		async 'find a goal and an idea with the search'(tab) {
			for (const [words, name] of [['high route', 'Cross the high route'], ['shelf that folds', 'A shelf that folds away']]) {
				await tab.goto(origin, { waitUntil: 'networkidle' });
				await tab.getByRole('button', { name: 'Search', exact: true }).first().click();
				await tab.getByRole('combobox').fill(words);
				await tab.getByRole('option', { name }).first().tap();
				await tab.getByRole('heading', { level: 1, name }).waitFor();
			}
		},
		async 'save a link from the search'(tab) {
			await tab.goto(origin, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'Search', exact: false }).first().click();
			await tab.getByRole('combobox').fill('save a link');
			await tab.getByRole('option', { name: /Save a link/ }).first().click();
			await tab.waitForURL(`${origin}/reading`);
			await tab.waitForFunction(() => document.activeElement?.closest('#capture'));
		},
		async 'follow a trip from graph to map and a film, then hide people'(tab) {
			await tab.goto(origin + '/explore?at=trip:' + trip.split('/').at(-1), { waitUntil: 'networkidle' });
			await tab.locator('.space[data-ready]').or(tab.getByText('This browser cannot draw the whole graph')).first().waitFor();
			await tab.getByRole('button', { name: 'Find a path' }).click();
			await tab.getByLabel('Path destination').selectOption('film:salt');
			await tab.getByText('How they connect').waitFor();
			await tab.getByText('Map', { exact: true }).filter({ has: tab.locator('input') }).click();
			await tab.waitForURL(/\/explore\/map\?at=trip:/);
			// The earlier map stays until the owner has compared both.
			await tab.goto(origin + '/explore?view=outlines&at=trip:' + trip.split('/').at(-1), { waitUntil: 'networkidle' });
			await tab.locator('.world .dot').first().waitFor();
			await tab.locator('aside .row').filter({ hasText: 'Salt air' }).first().click();
			await tab.getByText('Play a local copy').waitFor();
			const people = tab.getByRole('button', { name: /^People/ });
			await tab.locator('.filter summary').click();
			await tab.getByRole('button', { name: 'Show people' }).click();
			await people.waitFor();
			await tab.getByRole('button', { name: 'Hide people' }).click();
			await tab.getByRole('button', { name: 'Show people' }).waitFor();
			is('no person in the graph', await people.count(), 0);
		},
		async 'find a trip on the map, follow it to a film and load people only on request'(tab) {
			await tab.goto(origin + '/explore/map');
			const map = tab.locator('.map[data-ready]');
			// A browser without WebGL says so and links to the list.
			const without = tab.getByText('This browser cannot draw the map');
			await map.or(without).first().waitFor();
			if (await without.count()) return;
			// The apps keep the page open and name a record. An unknown one is not taken, so that the app loads the page with it.
			const isLeft = (id) => tab.evaluate((detail) => document.dispatchEvent(new CustomEvent('sjel-map-record', { detail, cancelable: true })), id);
			is('an unknown record is left to the app', await isLeft('trip:none'), true);
			is('the open map takes a record', await isLeft('trip:' + trip.split('/').at(-1)), false);
			await tab.getByRole('complementary', { name: 'Details' }).waitFor();
			await tab.keyboard.press('Escape');
			await tab.getByRole('complementary', { name: 'Details' }).waitFor({ state: 'detached' });
			const find = tab.getByRole('combobox', { name: 'Find on the map' });
			await find.fill('fjords by');
			await tab.getByRole('option', { name: /Fjords by train/ }).waitFor();
			await find.press('Enter');
			const details = tab.getByRole('complementary', { name: 'Details' });
			const more = details.getByRole('button', { name: 'Details', exact: true });
			const heading = details.getByRole('heading', { name: 'Fjords by train' });
			await more.or(heading).first().waitFor();
			if (await more.count()) await more.click();
			await heading.waitFor();
			await tab.waitForURL(/at=trip:/);
			await details.locator('.row').filter({ hasText: 'Seven Falls' }).first().click();
			await details.getByRole('heading', { name: 'Seven Falls' }).waitFor();
			await details.getByRole('button', { name: 'Close' }).click();
			await details.waitFor({ state: 'detached' });
			const layers = tab.getByRole('region', { name: 'Layers' });
			if (!(await layers.count())) await tab.getByRole('button', { name: 'Layers', exact: true }).click();
			const hosts = layers.getByRole('switch', { name: /People who host me/ });
			is('people are off', await hosts.isChecked(), false);
			const loaded = answerOf(tab, (answer) => answer.url().endsWith('/api/records/people/explore'));
			await hosts.click();
			is('people came', (await loaded).status(), 200);
			await layers.getByText('People go away when you leave this page.').waitFor();
			if (/person|hosts/.test(tab.url())) throw new Error('The address names people: ' + tab.url());
			await hosts.click();
			await layers.getByText('People load only when you switch them on.').waitFor();
			// The next visit opens at the same section with the same layers, without the people.
			await layers.getByRole('switch', { name: /^Films/ }).click();
			await tab.waitForURL(/[?&]c=.*layers=/);
			const section = new URL(tab.url()).searchParams.get('c');
			await tab.goto(origin + '/gear');
			await tab.goto(origin + '/explore/map');
			await map.waitFor();
			if (!(await layers.count())) await tab.getByRole('button', { name: 'Layers', exact: true }).click();
			is('the films stay off', await layers.getByRole('switch', { name: /^Films/ }).isChecked(), false);
			await layers.getByRole('switch', { name: /^Films/ }).click();
			await tab.waitForURL(/[?&]c=/);
			is('the map opens at the last section', new URL(tab.url()).searchParams.get('c'), section);
		},
		async 'judge an event on the map, meet a newer change and take it back'(tab) {
			const id = '77777777-0000-4000-8000-000000000001';
			await tab.goto(`${origin}/explore/map?at=event:${id}`);
			const details = tab.getByRole('complementary', { name: 'Details' });
			const more = details.getByRole('button', { name: 'Details', exact: true });
			const verdict = (name) => details.getByRole('group', { name: 'Verdict' }).getByRole('button', { name, exact: true });
			const open = async () => {
				await more.or(verdict('Go')).first().waitFor();
				if (await more.count()) await more.click();
				await verdict('Go').waitFor();
			};
			await open();
			await verdict('Go').click();
			await details.getByText('Verdict: Maybe → Go').waitFor();
			// Another device answers first. Nothing of it may be lost.
			const other = await tab.evaluate(async (id) => {
				const { revision } = await (await fetch('/api/records/events/' + id)).json();
				const answer = await fetch('/api/actions/judge', {
					method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
					body: JSON.stringify({ id, revision, values: { verdict: 'not', reason: 'Too loud' }, preview: false })
				});
				return answer.status;
			}, id);
			is('the other change', other, 200);
			const save = details.getByRole('button', { name: 'Save', exact: true });
			await save.click();
			await details.getByText('changed in the meantime').waitFor();
			await details.getByText('Verdict: Not → Go').waitFor();
			await save.click();
			await tab.getByRole('button', { name: 'Undo' }).click();
			await tab.getByText('Back as before').waitFor();
			await tab.reload();
			await open();
			is('the other verdict is back', await verdict('Not').getAttribute('aria-pressed'), 'true');
			// The device opens the graph in the way that it was left.
			await tab.goto(`${origin}/explore`);
			await tab.getByText('All', { exact: true }).filter({ has: tab.locator('input') }).click();
			await tab.getByText('List', { exact: true }).filter({ has: tab.locator('input') }).click();
			await tab.goto(`${origin}/explore`);
			is('the scope stays', await tab.locator('input[name="scope"]:checked').inputValue(), 'All');
			is('the view stays', await tab.locator('input[name="view"]:checked').inputValue(), 'List');
		},
		async 'turn the 3D graph, select a record with the keyboard and go back'(tab) {
			await tab.goto(origin + '/explore');
			const space = tab.getByRole('application', { name: /records and their links/ });
			// A browser without WebGL shows the small graph and says why.
			const small = tab.getByText('This browser cannot draw the whole graph');
			await tab.locator('.space[data-ready]').or(small).first().waitFor();
			if (await small.count()) return;
			await tab.getByText('3D', { exact: true }).click();
			await tab.getByRole('application', { name: /in 3D/ }).waitFor();
			// The keys work on the new positions.
			await tab.locator('.space[data-ready]').waitFor();
			const start = await tab.locator('aside h2').first().textContent();
			await space.focus();
			await tab.keyboard.press('ArrowRight');
			await tab.keyboard.press('Enter');
			const back = tab.getByRole('button', { name: 'Back' });
			await back.waitFor();
			const chosen = await tab.locator('aside h2').first().textContent();
			await tab.locator('.names [data-chosen]', { hasText: chosen.slice(0, 12) }).waitFor();
			await tab.locator('.filter summary').click();
			const trips = tab.getByRole('button', { name: /^Trips/ });
			await trips.click();
			is('trips are hidden', await trips.getAttribute('aria-pressed'), 'false');
			await tab.keyboard.press('Escape');
			await space.focus();
			await tab.keyboard.press('Escape');
			await back.waitFor({ state: 'detached' });
			is('the overview is back', await tab.locator('aside h2').first().textContent(), start);
		},
		async 'follow a goal to a board pin in Explore'(tab) {
			await tab.goto(origin + '/life/goals/55555555-0000-4000-8000-000000000000');
			await tab.getByRole('link', { name: 'Open in Explore' }).click();
			await tab.getByRole('link', { name: 'Open goal' }).waitFor();
			await tab.locator('aside .row').filter({ hasText: 'Quiet above the clouds' }).first().click();
			await tab.getByRole('link', { name: 'Open pin' }).click();
			await tab.getByRole('heading', { name: 'Picture', exact: true }).waitFor();
			await tab.getByRole('link', { name: 'Connections', exact: true }).click();
			await tab.locator('aside .row').filter({ hasText: 'Cross the high route' }).first().waitFor();
		},
		async 'see who uses a tool, follow it to a project and compare that with its template'(tab) {
			await tab.goto(origin + '/explore?by=area&view=list');
			await tab.getByRole('heading', { name: /^User interfaces/ }).waitFor();
			is('findings wait in the filter', await tab.locator('.list .row').filter({ hasText: 'GHSA-alpha' }).count(), 0);
			const details = tab.getByRole('complementary', { name: 'Details' });
			await tab.locator('.list .row').filter({ hasText: 'Beta' }).first().click();
			// The bakery has no tools of its own in the inventory, so its template speaks for it.
			const bakery = details.getByRole('link', { name: /^bakery through Site starter/ });
			await bakery.waitFor();
			await details.getByText('Direct', { exact: true }).click();
			await bakery.waitFor({ state: 'detached' });
			await details.getByText('1 more with one more tool between').waitFor();
			await details.getByRole('link', { name: /^Data starter/ }).click();
			await details.getByRole('heading', { name: 'Data starter' }).waitFor();
			await details.getByText('Not in the inventory: Btea').waitFor();
			await details.getByText('1 added · 1 missing').click();
			await details.getByText('Only in the template').waitFor();
			await details.getByRole('link', { name: /^auto/ }).click();
			await details.getByRole('heading', { name: 'auto', exact: true }).waitFor();
			await details.getByText('User interfaces', { exact: true }).click();
			await details.getByRole('link', { name: /^Alpha\/UI .*adopt/ }).waitFor();
			is('it fits the phone', await tab.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
		},
		async 'open Calendar from Home and change weeks'(tab) {
			await tab.goto(origin);
			await tab.getByRole('link', { name: 'Nightly checks failed' }).click();
			await tab.locator('#nightly').getByText('Failed · web').waitFor();
			await tab.getByText('Market day', { exact: true }).waitFor();
			await tab.getByText('Check the station map', { exact: true }).waitFor();
			await tab.getByRole('link', { name: 'Today’s calendar' }).click();
			await tab.getByRole('link', { name: 'Week', exact: true }).click();
			const next = tab.getByRole('link', { name: 'Next week' });
			const url = await next.getAttribute('href');
			await next.click();
			await tab.waitForURL(origin + url);
			await tab.locator('main h3').nth(6).waitFor();
			await tab.getByRole('link', { name: 'Museum tour' }).waitFor();
			is('seven days', await tab.locator('main h3').count(), 7);
			await tab.getByText('Calendars · 2 of 2').click();
			const shared = tab.getByRole('checkbox', { name: 'Salt Coast' });
			await shared.uncheck();
			await tab.getByText('Calendars · 1 of 2').waitFor();
			is('calendar width', await tab.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
			await tab.setViewportSize({ width: 320, height: 640 });
			is('large type fits the bottom bar', await tab.evaluate(() => {
				document.documentElement.style.fontSize = '160%';
				const nav = document.querySelector('nav[aria-label="Areas"]');
				return nav.scrollWidth <= nav.clientWidth && [...nav.querySelectorAll('a,button')].every((link) => link.scrollWidth <= link.clientWidth);
			}), true);
			await tab.goto(origin);
			await tab.getByText('Calendars · 1 of 2').waitFor();
			is('hidden on Home', await tab.getByText('Market day', { exact: true }).count(), 0);
			await tab.getByText('Calendars · 1 of 2').click();
			await tab.getByRole('checkbox', { name: /Personal/ }).uncheck();
			await tab.getByText('No calendars selected.').waitFor();
			await tab.getByRole('button', { name: 'Show all', exact: true }).click();
			await tab.getByText('Market day', { exact: true }).waitFor();
		},
		async 'load a new release, but never over input'(tab) {
			let asked = 0;
			tab.on('request', (request) => (asked += request.url().endsWith('/version.json') ? 1 : 0));
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			await tab.evaluate(() => (window.old = true));
			const isOld = () => tab.evaluate(() => window.old === true);
			const comeBack = async () => {
				await tab.evaluate(() => window.dispatchEvent(new Event('focus')));
				await tab.waitForLoadState('networkidle');
				await tab.waitForTimeout(500);
			};
			await comeBack();
			is('asks for the version', asked > 0, true);
			is('no release, no reload', await isOld(), true);
			await tab.route(/version\.json/, (route) => route.fulfill({ json: { version: 'next' } }));
			await tab.evaluate(() => document.querySelector('main').append(document.createElement('textarea')));
			await tab.locator('main textarea').last().fill('Half a sentence');
			await comeBack();
			is('the input stays', await tab.locator('main textarea').last().inputValue(), 'Half a sentence');
			await tab.getByRole('link', { name: 'Home', exact: true }).click();
			await tab.waitForURL(`${origin}/`);
			await tab.waitForFunction(() => window.old === undefined);
			await tab.waitForLoadState('networkidle');
			await tab.evaluate(() => (window.old = true));
			await Promise.all([tab.waitForEvent('load'), tab.evaluate(() => window.dispatchEvent(new Event('focus')))]);
			is('a new page after a release', await isOld(), false);
		},
		async 'choose a date in the calendar'(tab) {
			await tab.goto(`${origin}/calendar?date=2031-05-07&view=week`);
			const dates = tab.getByRole('button', { name: /choose another date/ });
			await dates.filter({ hasText: '5–11 May 2031' }).waitFor();
			// No browser lets a script choose in its own picker, so this stands for the choice.
			await tab.evaluate(() => {
				HTMLInputElement.prototype.showPicker = function () {
					this.value = '2031-06-18';
					this.dispatchEvent(new Event('change', { bubbles: true }));
				};
			});
			await dates.click();
			await tab.waitForURL(`${origin}/calendar?date=2031-06-18&view=week`);
			// With the keyboard, a date counts only after Return.
			const field = tab.getByLabel('Go to date');
			await field.focus();
			await field.press('ArrowUp');
			await field.fill('2031-07-02');
			is('no jump while typing', new URL(tab.url()).searchParams.get('date'), '2031-06-18');
			await field.press('Enter');
			await tab.waitForURL((url) => url.searchParams.get('date') === '2031-07-02' && url.searchParams.get('view') === 'week');
		},
		async 'move, zoom and open the timeline of the calendar'(tab) {
			await tab.goto(`${origin}/calendar?date=2031-05-07&view=week`);
			await tab.getByRole('link', { name: 'Timeline' }).click();
			await tab.waitForURL(`${origin}/calendar/timeline?date=2031-05-07`);
			// A phone has a list by day.
			await tab.getByRole('heading', { name: 'Wednesday 7 May' }).waitFor();
			await tab.getByText('Nothing planned').first().waitFor();
			await tab.goto(`${origin}/calendar/timeline`);
			await tab.getByRole('link', { name: 'Six days on the Salt Coast' }).waitFor();
			is('it fits the phone', await tab.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
			await tab.setViewportSize({ width: 1280, height: 800 });
			const view = tab.getByRole('group', { name: /^Timeline, / });
			const range = () => view.getAttribute('aria-label');
			const changed = (before) => tab.waitForFunction((old) => document.querySelector('[role=group][aria-label^="Timeline, "]').getAttribute('aria-label') !== old, before);
			const event = tab.getByRole('link', { name: /^Market day/ }).first();
			await event.waitFor();
			// Each day adds up while the arrow key repeats, and the address follows.
			let before = await range();
			await view.focus();
			await view.press('ArrowRight');
			await view.press('ArrowRight');
			await changed(before);
			await tab.waitForURL(/date=/);
			await view.press('Home');
			await tab.waitForFunction((old) => document.querySelector('[role=group][aria-label^="Timeline, "]').getAttribute('aria-label') === old, before);
			await tab.waitForURL((url) => !url.searchParams.has('date'));
			await view.press('-');
			await tab.waitForURL((url) => url.searchParams.get('days') === '42');
			await tab.getByRole('link', { name: 'Quarter' }).click();
			await tab.waitForURL((url) => url.searchParams.get('days') === '91');
			await tab.getByRole('link', { name: /^Winter cabin .*Idea/ }).waitFor();
			// A later quarter reads its own weeks.
			before = await range();
			await tab.getByRole('link', { name: 'Next quarter' }).click();
			await changed(before);
			await tab.getByRole('link', { name: 'Today', exact: true }).click();
			// The arrow keys go through the items of a lane, and a card shows what the short text leaves out.
			const task = tab.getByRole('link', { name: /^Renew the library card/ });
			await task.waitFor();
			await task.focus();
			await task.press('ArrowRight');
			is('the next task', await tab.evaluate(() => document.activeElement.textContent.trim().startsWith('Return the borrowed tent')), true);
			await tab.locator('.tip').getByText('Demo').waitFor();
			await tab.keyboard.press('Escape');
			is('the card closes', await tab.locator('.tip').count(), 0);
			await tab.keyboard.press('Enter');
			await tab.getByRole('heading', { name: 'Return the borrowed tent' }).waitFor();
		},
		async 'leave a page while it loads new data'(tab) {
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			let asked;
			const loading = new Promise((resolve) => (asked = resolve));
			await tab.route(/\/tasks\/__data\.json/, async (route) => {
				asked();
				await new Promise((resolve) => setTimeout(resolve, 3000));
				await route.continue().catch(() => {});
			});
			// A change on another device makes this page load again.
			const made = await tab.request.post(`${origin}/api/records/pins`, { headers: { 'X-Sjel': '1' }, data: { id: crypto.randomUUID(), name: 'Seen elsewhere' } });
			is('the change', made.status(), 200);
			await loading;
			await tab.goto(`${origin}/settings`);
			await tab.waitForTimeout(1000);
			is('the new page stays', new URL(tab.url()).pathname, '/settings');
		},
		async 'a new task names the one that it may repeat'(tab) {
			await tab.goto(`${origin}/tasks`);
			const known = (await tab.evaluate(() => [...document.querySelectorAll('main a[href^="/tasks/"]')].map((a) => a.textContent.trim()))).find((name) => name.split(' ').length > 2);
			await tab.getByRole('button', { name: 'New task' }).click();
			const form = tab.getByRole('dialog');
			await form.getByLabel('Name').fill('Zzyx');
			is('no hint for a new topic', await form.getByText('Similar:').count(), 0);
			await form.getByLabel('Name').fill(known);
			await form.getByText('Similar:').getByRole('link', { name: known }).tap();
			await tab.getByRole('heading', { level: 1, name: known }).waitFor();
		},
		async 'add a task, tick its steps, finish it and take that back'(tab) {
			await tab.goto(`${origin}/projects/plan/Projects/Demo/Demo`);
			await tab.getByRole('button', { name: 'New task' }).click();
			const form = tab.getByRole('dialog');
			await form.getByLabel('Name').fill('Invented errand');
			is('the project is known', await form.getByLabel('Project').inputValue(), 'Demo');
			await form.getByLabel('Note').fill('- [ ] First step\n- [ ] Second step');
			await form.getByRole('button', { name: 'Save' }).click();
			await tab.getByRole('link', { name: 'Invented errand' }).click();
			await tab.getByRole('checkbox', { name: 'Second step' }).check();
			await tab.getByRole('status').getByText('Saved.').waitFor();
			await tab.reload();
			is('second step', await tab.getByRole('checkbox', { name: 'Second step' }).isChecked(), true);
			is('first step', await tab.getByRole('checkbox', { name: 'First step' }).isChecked(), false);
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			await tab.locator('summary', { hasText: 'Demo' }).click();
			const tick = tab.getByRole('checkbox', { name: 'Finish Invented errand' });
			await tick.click();
			await tab.getByText('Done: “Invented errand”.').waitFor();
			await tick.waitFor({ state: 'hidden' });
			await tab.getByRole('button', { name: 'Undo' }).click();
			await tick.waitFor();
			await tab.reload({ waitUntil: 'networkidle' });
			await tab.locator('summary', { hasText: 'Demo' }).click();
			is('open again', await tick.isChecked(), false);
			await tab.goto(origin);
			await tab.getByRole('link', { name: 'Send the invented tax form' }).waitFor();
		},
		async 'sort the later tasks, with a key and with undo'(tab) {
			// Its own tasks, because Sort needs two and each run moves one.
			for (const name of ['Oil the garden bench', 'Wax the sledge'])
				await tab.request.post(`${origin}/api/records/tasks`, { headers: { 'X-Sjel': '1', Origin: origin }, data: { id: crypto.randomUUID(), name: `${name} ${crypto.randomUUID().slice(0, 4)}`, values: {} } });
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			const sheet = tab.getByRole('dialog', { name: 'Later' });
			const open = async () => {
				await tab.getByRole('button', { name: 'Sort' }).click();
				await sheet.waitFor();
			};
			const title = () => sheet.getByRole('heading', { level: 3 }).innerText();
			await open();
			const first = await title();
			await sheet.getByRole('button', { name: 'Next' }).click();
			const second = await title();
			is('the next card', second !== first, true);
			await sheet.getByRole('button', { name: 'Undo' }).click();
			await sheet.getByRole('heading', { level: 3, name: first }).waitFor();
			await tab.keyboard.press('1');
			await sheet.getByRole('heading', { level: 3, name: second }).waitFor();
			await sheet.getByRole('button', { name: 'Later' }).click();
			await sheet.getByRole('button', { name: 'Close' }).click();
			await tab.getByRole('region', { name: 'Now' }).getByRole('link', { name: first }).waitFor();
			await tab.reload({ waitUntil: 'networkidle' });
			await tab.getByRole('region', { name: 'Now' }).getByRole('link', { name: first }).waitFor();
			// What stays under Later does not come up again. With nothing left, a new round has all of them.
			await tab.evaluate(() => localStorage.clear());
			await open();
			is('it stayed under Later', await title(), second);
			// Undo keeps what another device decided since, and says so.
			const stored = async () => (await (await tab.request.get(`${origin}/api/records/tasks`)).json()).records.find((task) => task.name === second);
			const write = async (values) => {
				const { id, revision } = await stored();
				await tab.request.patch(`${origin}/api/records/tasks/${id}`, { headers: { 'X-Sjel': '1', Origin: origin }, data: { revision, values } });
			};
			const { fields } = await stored();
			const saved = answerOf(tab, (answer) => answer.request().method() === 'PATCH');
			await sheet.getByRole('button', { name: 'Next' }).click();
			await saved;
			await write({ due: '2099-01-01' });
			await sheet.getByRole('button', { name: 'Undo' }).click();
			await sheet.getByText(`“${second}” changed again since and keeps the newer values.`).waitFor();
			// The same flow in the other browser needs it under Later.
			await write({ status: fields.status ?? '', priority: fields.priority ?? '', due: fields.due ?? '' });
		},
		async 'finish a repeating task, see the next one and take it back'(tab) {
			// Its own name, because the other browser runs the same flow.
			const name = `Water the ferns ${Math.random().toString(36).slice(2, 6)}`;
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'New task' }).click();
			const form = tab.getByRole('dialog');
			await form.getByLabel('Name').fill(name);
			const day = (days) => new Date(Date.now() + days * 86_400_000).toISOString().slice(0, 10);
			await form.getByLabel('Due').fill(day(2));
			await form.getByLabel('Repeats').selectOption('weekly');
			await form.getByRole('button', { name: /^(Add|Save)/ }).click();
			const next = tab.getByRole('region', { name: 'Next' });
			await next.getByRole('listitem').filter({ hasText: name }).getByText('Every week').waitFor();
			const tasks = async () => (await (await tab.request.get(`${origin}/api/records/tasks`)).json()).records.filter((task) => task.name === name);
			await tab.getByRole('checkbox', { name: `Finish ${name}` }).click();
			await tab.getByText(new RegExp(`Done: “${name}”. Next: `)).waitFor();
			await next.getByRole('link', { name }).waitFor({ state: 'hidden' });
			is('the next one is a week later', (await tasks()).map(({ fields }) => `${fields.status ?? 'open'} ${fields.due}`).sort().join(), `done ${day(2)},open ${day(9)}`);
			await tab.getByRole('button', { name: 'Undo' }).click();
			await next.getByRole('link', { name }).waitFor();
			is('one undo takes both back', (await tasks()).length, 1);
			// The page of the task says the same.
			await next.getByRole('link', { name }).click();
			await tab.getByText('Every week', { exact: true }).waitFor();
			await tab.getByRole('button', { name: 'Done', exact: true }).click();
			await tab.getByText(/^Done\. Next: /).waitFor();
		},
		async 'choose several tasks and change them together, with one undo'(tab) {
			// Its own project, because other flows change the ones of the demo at the same time.
			const boat = 'abababab-0000-4000-8000-000000000000';
			await tab.request.post(`${origin}/api/records/projects`, { headers: { 'X-Sjel': '1', Origin: origin }, data: { id: boat, name: 'Paper boat', values: { next: 'Fold the hull.' } } });
			await tab.goto(`${origin}/tasks`, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'Select', exact: true }).click();
			const ticked = () => tab.getByRole('checkbox', { name: /^Choose / }).evaluateAll((all) => all.map((one) => `${one.checked ? '✓' : '○'} ${one.ariaLabel}`).join(', '));
			for (const name of ['Renew the library card', 'Return the borrowed tent']) {
				const before = await ticked();
				await tab.getByRole('checkbox', { name: `Choose ${name}` }).check().catch(async (error) => {
					throw new Error(`${error.message.split('\n')[0]} Before: ${before}. After: ${await ticked()}.`);
				});
			}
			await tab.getByText('2 selected').waitFor();
			await tab.getByRole('button', { name: 'Change', exact: true }).click();
			const sheet = tab.getByRole('dialog', { name: '2 tasks' });
			is('the same project', await sheet.getByLabel('Project').inputValue(), 'Demo');
			await sheet.getByRole('button', { name: 'Later' }).click();
			await tab.getByText('Later: 2 tasks.').waitFor();
			const next = tab.getByRole('region', { name: 'Next' });
			await next.getByRole('link', { name: 'Renew the library card' }).waitFor({ state: 'hidden' });
			await tab.getByRole('button', { name: 'Undo' }).click();
			await next.getByRole('link', { name: 'Renew the library card' }).waitFor();
			is('both are back', await next.getByRole('link', { name: 'Return the borrowed tent' }).count(), 1);
			await tab.getByRole('button', { name: 'Change Return the borrowed tent' }).click();
			await tab.getByRole('dialog').getByLabel('Project').fill('Paper boat');
			await tab.getByRole('dialog').getByRole('button', { name: 'Save' }).click();
			await tab.getByText('Paper boat: “Return the borrowed tent”.').waitFor();
			await tab.goto(`${origin}/projects/plan/${boat}`, { waitUntil: 'networkidle' });
			await tab.getByRole('link', { name: 'Return the borrowed tent' }).waitFor();
			// The next step as a task, and a task as the next step.
			await tab.getByRole('button', { name: 'Make a task' }).click();
			await tab.getByRole('checkbox', { name: 'Finish Fold the hull' }).waitFor();
			is('only once', await tab.getByRole('button', { name: 'Make a task' }).count(), 0);
			const step = tab.locator('section', { has: tab.getByRole('heading', { name: 'Next step' }) });
			await step.getByRole('button', { name: 'Edit' }).click();
			await step.getByRole('button', { name: 'Return the borrowed tent' }).click();
			await step.getByRole('button', { name: 'Edit' }).waitFor();
			is('the chosen step', await step.locator('.panel').innerText(), 'Return the borrowed tent');
		},
		async 'sort the projects, and take one answer back'(tab) {
			await tab.goto(`${origin}/projects`, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'Sort' }).click();
			const sheet = tab.getByRole('dialog', { name: 'Projects' });
			// Other flows change the other projects at the same time.
			const first = 'Repair the old radio';
			const title = sheet.getByRole('heading', { level: 3 });
			while ((await title.innerText()) !== first) await tab.keyboard.press('8');
			await sheet.getByRole('button', { name: 'Drop' }).click();
			await sheet.getByRole('heading', { level: 3, name: first }).waitFor({ state: 'hidden' });
			await sheet.getByRole('button', { name: 'Undo' }).click();
			await sheet.getByRole('heading', { level: 3, name: first }).waitFor();
			await sheet.getByRole('button', { name: 'Drop' }).click();
			await sheet.getByRole('button', { name: 'Close' }).click();
			await tab.locator('summary', { hasText: 'Closed' }).click();
			await tab.locator('details[open]').getByRole('link', { name: first }).waitFor();
		},
		async 'change the next step of a project and take it back'(tab) {
			await tab.goto(`${origin}/projects/plan/Projects/Demo/Demo`);
			const step = tab.locator('section', { has: tab.getByRole('heading', { name: 'Next step' }) });
			const old = await step.locator('.panel').innerText();
			await step.getByRole('button', { name: 'Edit' }).click();
			await step.getByRole('textbox', { name: 'Next step' }).fill('Call the [[Garden]] shop');
			await step.getByRole('button', { name: 'Save' }).click();
			await step.getByText('The Mac writes this').waitFor();
			await tab.reload();
			is('new step', await step.locator('.panel').innerText(), 'Call the Garden shop');
			await step.getByRole('button', { name: 'Take back' }).click();
			await step.getByText('The Mac writes this').waitFor({ state: 'hidden' });
			is('old step', await step.locator('.panel').innerText(), old);
		},
		async 'change a project that is a record, and undo it'(tab) {
			// The address of its note leads to the record.
			await tab.goto(`${origin}/projects/plan/Projects/Demo/Garden/Garden`, { waitUntil: 'networkidle' });
			is('one address', new URL(tab.url()).pathname, '/projects/plan/99999999-0000-4000-8000-000000000000');
			const step = tab.locator('section', { has: tab.getByRole('heading', { name: 'Next step' }) });
			await step.getByRole('button', { name: 'Edit' }).click();
			await step.getByRole('textbox', { name: 'Next step' }).fill('Dig the first bed');
			await step.getByRole('button', { name: 'Save' }).click();
			await tab.getByRole('status').getByText('Saved.').waitFor();
			await tab.reload({ waitUntil: 'networkidle' });
			is('new step', await step.locator('.panel').innerText(), 'Dig the first bed');
			await tab.getByRole('button', { name: 'Edit the project' }).click();
			const form = tab.getByRole('dialog');
			await form.getByLabel('State').selectOption('done');
			await form.getByLabel('Goal').selectOption({ label: 'Climb twice a week' });
			await form.getByRole('button', { name: 'Save' }).click();
			await tab.getByRole('link', { name: 'Climb twice a week' }).waitFor();
			await tab.getByRole('button', { name: 'Undo' }).click();
			await tab.getByRole('link', { name: 'A flat that is finished' }).click();
			await tab.getByRole('link', { name: 'Garden' }).waitFor();
		},
		async 'see a newer step before replacing it'(tab) {
			const id = '99999999-0000-4000-8000-000000000001';
			await tab.goto(`${origin}/projects/plan/${id}`, { waitUntil: 'networkidle' });
			const step = tab.locator('section', { has: tab.getByRole('heading', { name: 'Next step' }) });
			await step.getByRole('button', { name: 'Edit' }).click();
			await step.getByRole('textbox', { name: 'Next step' }).fill('My own step');
			await elsewhere(tab, 'projects', id, { next: 'From the phone' });
			await away(tab, `/projects/plan/${id}`);
			await step.getByText('Changed in the meantime: “From the phone”.').waitFor();
			is('typed step stays', await step.getByRole('textbox', { name: 'Next step' }).inputValue(), 'My own step');
			// A change that the page did not load yet is refused first.
			await elsewhere(tab, 'projects', id, { next: 'Later from the phone' });
			await step.getByRole('button', { name: 'Replace it' }).click();
			await step.getByText('nothing was saved yet').waitFor();
			await step.getByText('Changed in the meantime: “Later from the phone”.').waitFor();
			await step.getByRole('button', { name: 'Replace it' }).click();
			await tab.getByRole('status').getByText('Saved.').waitFor();
			is('the second try is meant', await step.locator('.panel').innerText(), 'My own step');
		},
		async 'write the plan of a project outside the vault'(tab) {
			await tab.goto(`${origin}/projects/plan/Workshop/Bench`);
			await tab.getByRole('button', { name: 'Edit text' }).click();
			await tab.getByLabel('Project text · Markdown').fill('Use **oak** for the seat.');
			await tab.getByText('Preview', { exact: true }).click();
			await tab.locator('details').getByText('oak', { exact: true }).waitFor();
			await tab.getByRole('button', { name: 'Save text' }).click();
			await tab.getByText('Waiting for the Mac').waitFor();
			await tab.reload();
			await tab.getByText('oak', { exact: true }).waitFor();
			is('one submission at a time', await tab.getByRole('button', { name: 'Edit text' }).count(), 0);
		},
		async 'write a journal entry, take one back and change a month'(tab) {
			await tab.goto(`${origin}/journal`, { waitUntil: 'networkidle' });
			const write = async (words) => {
				await tab.getByLabel('What do you want to remember?').fill(words);
				await tab.getByRole('button', { name: 'Save entry' }).click();
				await tab.getByText(words.split('\n')[0]).waitFor();
			};
			await write('Found the old key.\n\nIt opens the shed.');
			await write('A mistake.');
			await tab.locator('.entry', { hasText: 'A mistake.' }).getByRole('button', { name: 'Take back' }).click();
			await tab.getByText('A mistake.').waitFor({ state: 'detached' });
			await tab.reload();
			await tab.getByText('Found the old key.').waitFor();
			await tab.getByLabel(/Search all/).fill('cold stones');
			await tab.getByRole('button', { name: 'Search', exact: true }).last().click();
			await tab.getByRole('link', { name: 'May 2030' }).click();
			await tab.getByRole('heading', { level: 1, name: 'May 2030' }).waitFor();
			await tab.getByText('What worked').waitFor();
			await tab.getByRole('button', { name: 'Edit text' }).click();
			await tab.getByLabel('Journal text · Markdown').fill('Only the **sea**.');
			await tab.getByRole('button', { name: 'Save text' }).click();
			await tab.getByText('Waiting for the Mac').waitFor();
			await tab.reload();
			await tab.getByText('sea', { exact: true }).waitFor();
		},
		async 'keep journal words after a lost answer'(tab) {
			await tab.goto(`${origin}/journal`, { waitUntil: 'networkidle' });
			const words = tab.getByLabel('What do you want to remember?');
			const save = tab.getByRole('button', { name: 'Save entry' });
			// The server gets the entry, and its answer never arrives.
			await tab.route('**/api/journal', async (route) => {
				await route.fetch();
				await route.abort();
			}, { times: 1 });
			await words.fill('The first thought.');
			await save.click();
			await tab.getByText('No connection. The change was not saved.').waitFor();
			await words.fill('The first thought. And a second one.');
			await save.click();
			await tab.getByText('The first version of this entry is saved already.').waitFor();
			is('the words stay', await words.inputValue(), 'The first thought. And a second one.');
			await save.click();
			await tab.locator('.entry', { hasText: 'And a second one.' }).waitFor();
			is('both are there', await tab.locator('.entry', { hasText: 'The first thought.' }).count(), 2);
		},
		async 'plan a trip'(tab) {
			await tab.goto(`${origin}/trips`);
			await tab.getByRole('button', { name: 'Add', exact: true }).click();
			await tab.getByRole('link', { name: 'Trains' }).last().waitFor();
			await tab.getByRole('button', { name: 'New trip' }).click();
			await tab.getByLabel('Name').fill('Invented weekend');
			await tab.getByLabel('I know the dates').check();
			await tab.getByLabel('First day').fill('2031-05-02');
			await tab.getByLabel('Last day').fill('2031-05-04');
			await tab.getByRole('button', { name: 'Create the trip' }).click();
			await tab.getByRole('heading', { level: 1, name: 'Invented weekend' }).waitFor();
			await tab.getByLabel('Add an item').fill('10:30 Invented museum');
			await saved(tab, () => tab.getByLabel('Add an item').press('Enter'));
			await tab.reload();
			const item = tab.locator('[data-item]').first();
			is('the time read from the text', (await item.locator('.time').innerText()).trim(), '10:30');
			is('the name without the time', await item.locator('.what').innerText(), 'Invented museum');
			is('days', await tab.locator('[data-day]').count(), 3);
		},
		async 'fill the open nights of a trip from the shortlist and with a guesthouse'(tab) {
			const write = (path, data) => tab.request.post(`${origin}/api${path}`, { headers: { 'X-Sjel': '1' }, data });
			is('the place is saved', (await write('/records/places', { id: crypto.randomUUID(), name: 'Invented lodge', values: { kind: 'guesthouse' }, text: '' })).status(), 200);
			const stay = { kind: 'stay', currency: 'EUR' };
			const made = await write('/trips', { title: 'Invented nights', start: '2031-08-01', end: '2031-08-05', timezone: 'Europe/Berlin', currency: 'EUR', operations: [
				{ type: 'add_booking', date: '2031-08-01', item: { ...stay, id: 'inn', title: 'Invented inn', end_days: 1 }, source: { id: 'mail', title: 'Mail', url: `https://mail.example/${crypto.randomUUID()}`, notes: '' } },
				...['hut', 'barn'].map((id) => ({ type: 'add_option', option: { ...stay, id, title: `Invented ${id}`, price_minor: 6200, price_note: 'per night' } }))
			] });
			is('the trip is saved', made.status(), 200);
			const path = `/trips/${(await made.json()).id}`;
			const days = async () => (await (await tab.request.get(`${origin}/api${path}`)).json()).plan.days;
			/** The nights and the price of the stay that starts on each day. */
			const stays = async () => (await days()).map(({ items }) => items.filter(({ kind }) => kind === 'stay').map(({ end_days, cost_minor }) => `${end_days}:${cost_minor}`).join()).join('|');
			const [, second, third] = await days();

			await tab.goto(`${origin}${path}?day=${third.id}`, { waitUntil: 'networkidle' });
			await tab.getByRole('link', { name: /No stay for this night.*2 on the shortlist/ }).tap();
			await tab.getByRole('button', { name: 'Compare' }).tap();
			await tab.getByRole('button', { name: 'Choose… Invented hut' }).tap();
			const put = tab.getByRole('button', { name: 'Put it into the plan', exact: true });
			await tab.waitForFunction(() => document.activeElement?.closest('form.panel'));
			is('the button is on the screen', await put.evaluate((button) => button.getBoundingClientRect().bottom < innerHeight), true);
			is('the night that led here', await tab.getByLabel('Day', { exact: true }).inputValue(), third.id);
			is('the open nights from there', await tab.getByLabel('Nights').inputValue(), '2');
			is('a price per night is no total', await tab.getByLabel('Total price, EUR').inputValue(), '');
			await tab.getByText('The noted price is €62, per night.').waitFor();
			await saved(tab, () => put.tap());
			is('the hut covers two nights', await stays(), '1:null||2:null||');

			await tab.goto(`${origin}${path}?day=${second.id}`, { waitUntil: 'networkidle' });
			await tab.getByRole('link', { name: /No stay for this night.*1 on the shortlist/ }).waitFor();
			await tab.getByLabel('Add an item').fill('Invented lodge');
			await saved(tab, () => tab.getByRole('button', { name: /^Invented lodge/ }).tap());
			await tab.getByText('No stay for this night').waitFor({ state: 'detached' });
			is('the guesthouse covers the night', await stays(), '1:null|1:null|2:null||');
		},
		async 'give a trip a picture and take it away'(tab) {
			await tab.goto(`${origin}/trips`);
			const large = tab.locator('main a img');
			await large.waitFor();
			// A tap before the page is alive does nothing.
			await tab.goto(origin + trip, { waitUntil: 'networkidle' });
			const old = (await (await tab.request.get(`${origin}/api${trip}`)).json()).plan.picture;
			await tab.getByRole('button', { name: 'Edit the trip' }).click();
			// First the two copies go up, then the trip changes.
			const change = answerOf(tab, (r) => r.url().endsWith('/changes'));
			await tab.getByLabel('Change the picture').evaluate(async (input) => {
				const canvas = new OffscreenCanvas(40, 30);
				canvas.getContext('2d').fillRect(0, 0, 40, 30);
				const files = new DataTransfer();
				files.items.add(new File([await canvas.convertToBlob({ type: 'image/png' })], 'invented.png', { type: 'image/png' }));
				input.files = files.files;
				input.dispatchEvent(new Event('change', { bubbles: true }));
			});
			is('the trip is saved', (await change).status(), 200);
			const { picture } = (await (await tab.request.get(`${origin}/api${trip}`)).json()).plan;
			is('a new picture', picture.length === 64 && picture !== old, true);
			await tab.goto(`${origin}/trips`);
			is('the picture leads', await large.getAttribute('src'), `/api/life/pictures/${picture}`);
			await tab.goto(origin + trip, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'Edit the trip' }).click();
			await saved(tab, () => tab.getByRole('button', { name: 'Remove', exact: true }).click());
			await tab.goto(`${origin}/trips`);
			is('no picture', await large.count(), 0);
		},
		async 'follow the next stop without losing a planning day'(tab) {
			const { plan } = await (await tab.request.get(`${origin}/api${trip}`)).json();
			const [arrival, today, cliffs] = plan.days;
			await tab.clock.setFixedTime(new Date(`${arrival.date}T08:00:00Z`));
			await tab.goto(`${origin}${trip}?day=deleted`);
			const active = tab.locator('[data-day][aria-current]');
			const next = tab.locator('.next');
			await next.getByText('Flight ZZ 101', { exact: true }).waitFor();
			is('missing day falls back to today', await active.getAttribute('data-day'), arrival.id);
			is('local departure', (await next.innerText()).includes('10:35 Berlin'), true);
			is('local arrival', (await next.innerText()).includes('12:50 Lisbon'), true);
			const link = next.getByRole('link', { name: /Directions to Example City/ });
			is('route to departure', new URL(await link.getAttribute('href')).searchParams.get('destination'), 'Example City');
			await tab.locator('[data-day]').nth(2).click();
			await next.getByRole('button').click();
			await tab.getByRole('dialog').waitFor();
			await tab.keyboard.press('Escape');
			await tab.getByRole('dialog').waitFor({ state: 'hidden' });
			is('preview keeps the day', await active.getAttribute('data-day'), cliffs.id);
			await tab.reload();
			is('reload keeps the day', await active.getAttribute('data-day'), cliffs.id);
			await tab.goto(`${origin}${trip}?day=${cliffs.id}&item=tower`);
			await tab.getByRole('dialog').waitFor();
			is('item links open their own day', await active.getAttribute('data-day'), today.id);
			await tab.keyboard.press('Escape');
			await tab.waitForURL((url) => !url.searchParams.has('item'));
			await tab.getByText('45 min between stops').waitFor();
		},
		async 'compare a trip without a length'(tab) {
			const { trips } = await (await tab.request.get(`${origin}/api/trips`)).json();
			const blank = trips.find((t) => t.title === 'Night trains, someday');
			await tab.goto(`${origin}/trips/compare?trip=${blank.id}&trip=${trip.split('/').at(-1)}`);
			const length = tab.getByRole('row').filter({ has: tab.getByRole('rowheader', { name: 'Length' }) });
			const idea = length.getByRole('cell').filter({ hasText: 'Night trains, someday' });
			is('no duration for an empty idea', (await idea.innerText()).includes('Not known'), true);
			is('dated trip still has a duration', (await length.innerText()).includes('6 days'), true);
		},
		async 'follow an event of a trip to its place'(tab) {
			await tab.goto(origin + trip);
			await tab.locator('summary', { hasText: 'Overview' }).first().click();
			await tab.getByText(/^Prepare this trip · 1 possible event/).click();
			const event = tab.locator('section').filter({ has: tab.getByRole('link', { name: 'Lantern concert' }) }).last();
			await event.getByRole('button', { name: /^View / }).waitFor();
			await event.getByRole('link', { name: 'Tide Market' }).click();
			await tab.getByRole('heading', { level: 1, name: 'Tide Market' }).waitFor();
			await tab.goBack();
			// The overview is open again, where the event stands.
			await tab.getByText(/^Prepare this trip · 1 possible event/).waitFor();
		},
		async 'find who I did not see for long, and the places still to visit'(tab) {
			await tab.goto(`${origin}/people`, { waitUntil: 'networkidle' });
			await tab.getByLabel('Order').selectOption({ label: 'Longest without contact' });
			await tab.waitForURL(/sort=oldest/);
			is('the oldest contact comes first', await tab.locator('.rows .name').first().innerText(), 'Ada Example');
			await tab.getByLabel('Filter').selectOption('-');
			await tab.waitForURL(/filter=-/);
			await tab.getByRole('link', { name: 'Ben Sample' }).waitFor();
			is('who is complete is gone', await tab.getByRole('link', { name: 'Ada Example' }).count(), 0);
			await tab.goto(`${origin}/places?filter=-`);
			await tab.getByText(/^Still to visit/).waitFor({ state: 'attached' });
			is('the address opens the filter', await tab.getByLabel('Filter').inputValue(), '-');
		},
		async 'keep a person'(tab) {
			await tab.goto(`${origin}/people`);
			await tab.getByRole('button', { name: 'New person' }).click();
			await tab.getByLabel('Name', { exact: true }).fill('Invented Person');
			await tab.getByLabel('Last contact').fill('2031-05-02');
			await tab.getByLabel('Interests').fill('Maps\nBoats');
			await saved(tab, () => tab.getByRole('button', { name: 'Save' }).click());
			await tab.getByRole('heading', { level: 1, name: 'Invented Person' }).waitFor();
			await tab.reload();
			await tab.getByText('Maps, Boats').first().waitFor();
			await tab.getByRole('button', { name: 'Edit' }).click();
			await tab.getByLabel('Note', { exact: true }).fill('An invented note');
			await saved(tab, () => tab.getByRole('button', { name: 'Save' }).click());
			await tab.getByText('An invented note').first().waitFor();
			await tab.getByRole('button', { name: 'Edit' }).click();
			await tab.getByRole('button', { name: 'Delete…' }).click();
			await saved(tab, () => tab.getByRole('button', { name: 'Delete', exact: true }).click());
			await tab.getByText('Deleted “Invented Person”.').waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo' }).click());
			await tab.getByRole('link', { name: 'Invented Person' }).click();
			await tab.getByText('An invented note').first().waitFor();
		},
		async 'add gear'(tab) {
			await tab.goto(`${origin}/gear`);
			await tab.getByRole('button', { name: 'New item' }).click();
			await tab.getByLabel('Name', { exact: true }).fill('Invented lamp');
			await tab.getByLabel('Room', { exact: true }).last().fill('Hall');
			await saved(tab, () => tab.getByRole('button', { name: 'Save' }).click());
			await tab.getByRole('heading', { level: 1, name: 'Invented lamp' }).waitFor();
			await tab.getByRole('button', { name: 'Name and note' }).click();
			await tab.getByLabel('Number owned').fill('2');
			await saved(tab, () => tab.getByRole('button', { name: 'Save' }).click());
			await tab.reload();
			await tab.getByText('Hall').first().waitFor();
		},
		async 'save a train without timetable search'(tab) {
			await tab.goto(`${origin}/journeys`);
			await tab.getByText('Add a train by hand', { exact: true }).click();
			await tab.getByRole('link', { name: 'Six days on the Salt Coast' }).click();
			const entry = tab.getByLabel('Add to Trains');
			await entry.fill('08:15-12:55 Invented Express €45');
			await saved(tab, () => entry.press('Enter'));
			await tab.reload();
			await tab.getByText('Invented Express', { exact: true }).waitFor();
			const { plan } = await (await tab.request.get(`${origin}/api${trip}`)).json();
			const train = plan.shortlist.find((o) => o.title === 'Invented Express');
			is('manual train', train.kind, 'train');
			is('departure', train.time, '08:15');
			is('not a booking', train.state, 'unverified');
		},
		async 'search, start something and go there'(tab) {
			await tab.goto(`${origin}/projects`);
			const box = tab.getByRole('combobox');
			const active = () => box.evaluate((input) => document.getElementById(input.getAttribute('aria-activedescendant'))?.innerText.split('\n')[0]);
			// The page takes the key once its script runs.
			await tab.getByRole('button', { name: 'Search', exact: true }).first().click();
			await box.waitFor();
			await box.fill('rain jack');
			await tab.getByRole('option', { name: /Rain Jacket/ }).waitFor();
			is('the first result is active', await active(), 'Rain Jacket');
			await box.press('Enter');
			await tab.getByRole('heading', { level: 1, name: 'Rain Jacket' }).waitFor();
			await tab.keyboard.press(await tab.evaluate(() => (/Mac|iPhone|iPad/.test(navigator.platform) ? 'Meta+k' : 'Control+k')));
			await box.waitFor();
			const first = await active();
			await box.press('ArrowDown');
			is('the arrow moves on', (await active()) !== first, true);
			await box.press('ArrowUp');
			is('and back', await active(), first);
			await box.fill('ada');
			await tab.getByText('Nothing matches “ada”.').waitFor();
			is('no people, only a new task', (await tab.getByRole('option').allInnerTexts()).join().trim(), ['New task “ada”'].join());
			await box.press('Escape');
			await box.waitFor({ state: 'hidden' });
			await tab.getByRole('button', { name: 'Search', exact: true }).first().click();
			await box.fill('new place');
			await box.press('Enter');
			await tab.getByRole('dialog').getByLabel('Name', { exact: true }).waitFor();
			is('the page of the form', new URL(tab.url()).pathname, '/places');
		},
		async 'open a walkthrough from Search with the room policy'(tab) {
			// The demo has only a plan. Give Search a walkthrough link to the same room.
			const href = '/rooms/Demo%20flat/2026-01-31_1830';
			const entry = { kind: 'action', title: 'Walk inside the latest scan', detail: 'Demo flat', href, more: 'Gaussian splat' };
			await tab.route('**/api/search', (route) => route.fulfill({ json: { entries: [entry] } }));
			for (const via of ['tap', 'Enter']) {
				await tab.goto(origin);
				if (via === 'Enter') await tab.evaluate(() => (document.documentElement.style.fontSize = '160%'));
				await tab.getByRole('button', { name: 'Search', exact: true }).first().click();
				const box = tab.getByRole('combobox');
				await box.fill('splat');
				const result = tab.getByRole('option', { name: /Walk inside/ });
				is('the whole action fits', await result.locator('.title').evaluate((title) => title.scrollWidth <= title.clientWidth), true);
				const [response] = await Promise.all([
					tab.waitForResponse((r) => r.url() === origin + href && r.request().isNavigationRequest()),
					via === 'tap' ? result.tap() : box.press('Enter')
				]);
				is(`room policy from ${via}`, response.headers()['content-security-policy'].includes('wasm-unsafe-eval'), true);
				await tab.waitForURL(origin + href);
			}
		},
		async 'type in a search before the page has started'(tab) {
			let start;
			const held = new Promise((resolve) => (start = resolve));
			await tab.route('**/_app/**/*.js', async (route) => {
				await held;
				await route.continue();
			});
			await tab.goto(`${origin}/gear`, { waitUntil: 'commit' });
			const search = tab.getByRole('searchbox', { name: 'Search gear' });
			await search.pressSequentially('jacket');
			start();
			await tab.getByText('1 of 12 items').or(tab.getByText('1 of 13 items')).waitFor();
			is('the field keeps the letters', await search.inputValue(), 'jacket');
			is('the address holds the filter', new URL(tab.url()).searchParams.get('q'), 'jacket');
		},
		async 'filter without a request and go back at once'(tab) {
			await tab.goto(`${origin}/gear`);
			const asked = [];
			tab.on('request', (request) => asked.push(new URL(request.url()).pathname));
			await tab.getByRole('searchbox', { name: 'Search gear' }).pressSequentially('jacket');
			await tab.getByText('1 of 12 items').or(tab.getByText('1 of 13 items')).waitFor();
			is('the address holds the filter', new URL(tab.url()).searchParams.get('q'), 'jacket');
			is('requests for the letters', asked.filter((path) => path.includes('__data')).length, 0);
			// The first visit has no copy until the page is left, so its copy has to arrive first.
			const copy = answerOf(tab, (response) => new URL(response.url()).pathname === '/gear/__data.json');
			await tab.getByRole('link', { name: 'Rain Jacket' }).click();
			await tab.getByRole('heading', { level: 1, name: 'Rain Jacket' }).waitFor();
			await (await copy).finished();
			let release;
			const held = new Promise((resolve) => (release = resolve));
			await tab.route('**/__data.json*', async (route) => {
				await held;
				await route.continue();
			});
			await tab.goBack();
			await tab.getByRole('heading', { level: 1, name: 'Gear' }).waitFor();
			is('the list keeps its filter', await tab.getByRole('searchbox', { name: 'Search gear' }).inputValue(), 'jacket');
			release();
			// A write drops the copies, so the list never shows the old name again.
			await tab.getByRole('link', { name: 'Rain Jacket' }).click();
			await tab.getByRole('button', { name: 'Name and note' }).click();
			await tab.getByLabel('Name', { exact: true }).last().fill('Rain Jacket, mended');
			await saved(tab, () => tab.getByRole('button', { name: 'Save' }).last().click());
			await tab.getByRole('heading', { level: 1, name: 'Rain Jacket, mended' }).waitFor();
			await tab.goBack();
			await tab.getByRole('link', { name: 'Rain Jacket, mended' }).waitFor();
			await tab.getByRole('link', { name: 'Rain Jacket, mended' }).click();
			await tab.getByRole('button', { name: 'Name and note' }).click();
			await tab.getByLabel('Name', { exact: true }).last().fill('Rain Jacket');
			await saved(tab, () => tab.getByRole('button', { name: 'Save' }).last().click());
		},
		async 'open a row beside its list on a wide screen'(tab) {
			await tab.setViewportSize({ width: 1440, height: 900 });
			await tab.goto(`${origin}/gear`);
			const row = tab.getByRole('link', { name: 'Rain Jacket' });
			await row.click();
			const panel = tab.getByRole('complementary', { name: 'Rain Jacket' });
			await panel.getByRole('link', { name: 'Open the page' }).waitFor();
			is('the address holds it', new URL(tab.url()).searchParams.has('open'), true);
			is('the list stays', await tab.getByRole('heading', { level: 1, name: 'Gear' }).count(), 1);
			is('the row says so', await row.getAttribute('aria-current'), 'true');
			await tab.goBack();
			await panel.waitFor({ state: 'detached' });
			await row.click();
			await panel.getByRole('link', { name: 'Open the page' }).click();
			await tab.getByRole('heading', { level: 1, name: 'Rain Jacket' }).waitFor();
		},
		async 'pack gear'(tab) {
			await tab.goto(`${origin}/gear/packing`);
			await tab.getByRole('link', { name: 'Pack for Six days on the Salt Coast' }).click();
			await tab.waitForURL(`${origin}${trip}?view=packing`);
			const sum = tab.getByText(/^\d+ of \d+ packed$/);
			const [done, all] = (await sum.innerText()).match(/\d+/g).map(Number);
			await tab.getByText(/Prepare this trip/).tap();
			await tab.getByText('Beach morning', { exact: true }).waitFor();
			await saved(tab, () => tab.getByRole('button', { name: /Add selected to packing \(1\)/ }).tap());
			await tab.getByText('Swim Shorts · On list').waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo last addition' }).tap());
			await tab.getByRole('checkbox', { name: 'Swim Shorts' }).waitFor();
			await tab.getByText(/Prepare this trip/).tap();
			await saved(tab, () => tab.getByRole('checkbox', { name: 'USB-C Charger' }).check());
			await tab.getByRole('button', { name: 'Choose gear' }).click();
			await saved(tab, () => tab.getByRole('button', { name: 'Add Headphones' }).first().click());
			await tab.reload();
			is('packed', await sum.innerText(), `${done + 1} of ${all + 1} packed`);
			const study = tab.locator('section', { has: tab.getByRole('heading', { name: /^Study/ }) });
			// A tap before the page is alive does nothing.
			await tab.waitForLoadState('networkidle');
			await tab.getByText('By place', { exact: true }).tap();
			is('the same tick, by place', await study.getByRole('checkbox', { name: 'USB-C Charger' }).isChecked(), true);
			is('lines without a place come last', /^No place yet/.test(await tab.locator('.packing h2').last().innerText()), true);
		},
		async 'see a trip together'(tab) {
			// The flight is over, so only the item still has its ticket. Sjel opens the PDF from the vault of the device.
			await tab.goto(`${origin}${trip}?item=flight`, { waitUntil: 'networkidle' });
			is('the ticket opens in Sjel', await tab.getByRole('dialog').getByRole('link', { name: 'Ticket ZZ101' }).first().getAttribute('href'), 'sjel://ticket?file=Atlas%2FEvents%2FTrips%2FTickets%2FZZ101-ticket.pdf');
			await tab.goto(`${origin}${trip}`, { waitUntil: 'networkidle' });
			const card = tab.locator('details', { hasText: 'Overview' }).first();
			const summary = card.locator('summary').first();
			is('the closed line says what is open', /2 nights without a stay.*1 day.*\d more/.test(await summary.innerText()), true);
			await summary.tap();
			await tab.waitForURL((url) => url.searchParams.has('overview'));
			await card.getByText(/Booking email/).waitFor();
			await card.getByText('Study:', { exact: true }).waitFor();
			await tab.reload({ waitUntil: 'networkidle' });
			await card.getByRole('button', { name: 'Bus to the lakes' }).tap();
			await tab.getByRole('dialog').waitFor();
			await tab.keyboard.press('Escape');
			await tab.getByRole('dialog').waitFor({ state: 'hidden' });
			await card.locator('dd button').first().tap();
			await tab.waitForURL((url) => url.searchParams.has('day') && url.searchParams.has('overview'));
			await card.getByRole('link', { name: 'Stays (2)' }).tap();
			await tab.getByText('Three Lakes Inn', { exact: true }).waitFor();
			await tab.goBack();
			await card.getByText('Still open', { exact: true }).waitFor();
			await card.getByRole('link', { name: 'Packing' }).tap();
			await tab.getByText(/^\d+ of \d+ packed$/).waitFor();
		},
		async 'use the map'(tab) {
			await tab.goto(`${origin}${trip}/map`);
			await tab.getByRole('button', { name: 'Show the map' }).click();
			const pins = tab.locator('gmp-advanced-marker');
			await pins.first().waitFor();
			const all = await pins.count();
			const picker = tab.getByLabel('Show', { exact: true });
			const day = await picker.locator('option', { hasText: 'Old town' }).getAttribute('value');
			await picker.selectOption(day);
			const route = tab.getByRole('button', { name: 'Show the route' });
			await route.click();
			await tab.getByText(/km in total/).waitFor();
			is('the picker keeps the day', await picker.inputValue(), day);
			const some = await pins.count();
			is('a day has fewer pins than the trip', some > 1 && some < all, true);
			is('one leg between two pins', await tab.locator('.leg').count(), some - 1);
			const cliffs = await picker.locator('option', { hasText: 'Cliffs' }).getAttribute('value');
			await picker.selectOption(cliffs);
			await tab.getByRole('link', { name: 'Back to the trip' }).click();
			is('back from map keeps the chosen day', await tab.locator('[data-day][aria-current]').getAttribute('data-day'), cliffs);
		},
		async 'try a wish in a room'(tab) {
			await tab.goto(`${origin}/gear/g-shelf`);
			await tab.getByText('Try in a room').tap();
			await tab.getByRole('link', { name: /Demo flat/ }).tap();
			const place = tab.getByRole('button', { name: /Place Oak Shelf/ });
			await place.tap();
			await tab.getByRole('heading', { name: 'Oak Shelf' }).waitFor();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await place.waitFor();
			await place.tap();
			await tab.reload();
			await tab.getByRole('button', { name: /Find Oak Shelf/ }).tap();
			await tab.getByRole('heading', { name: 'Oak Shelf' }).waitFor();
		},
		async 'arrange the board, collect on it and make a goal'(tab) {
			await tab.goto(`${origin}/life/board`);
			const pin = tab.locator('.svelte-flow__node-pin', { hasText: 'Mornings like this' });
			// A drag may still show fractional coordinates when the save finishes.
			// Canvas.settle stores whole board units. Reload and undo must restore them exactly.
			const place = (dragging = false) => pin.evaluate((node, round) => {
				const { e, f } = new DOMMatrixReadOnly(getComputedStyle(node).transform);
				return round ? Math.round(e) + ',' + Math.round(f) : e + ',' + f;
			}, dragging);
			await pin.waitFor();
			await tab.waitForTimeout(300);
			const drag = async (x, y) => {
				const box = await pin.boundingBox();
				await tab.mouse.move(box.x + box.width / 2, box.y + box.height / 3);
				await tab.mouse.down();
				await tab.mouse.move(box.x + box.width / 2 + x / 2, box.y + box.height / 3 + y / 2, { steps: 4 });
				await tab.mouse.move(box.x + box.width / 2 + x, box.y + box.height / 3 + y, { steps: 4 });
				await tab.mouse.up();
			};
			const start = await place();
			await drag(20, 30);
			is('looking around moves no pin', await place(), start);
			await tab.getByRole('button', { name: 'Arrange' }).tap();
			await saved(tab, () => drag(30, 60));
			await tab.getByText('Moved.').waitFor();
			const settled = () => tab.locator('.action button:enabled', { hasText: 'Tidy up' }).waitFor();
			const moved = await place(true);
			await settled();
			is('the pin moved', moved === start, false);
			const stored = await pin.evaluate(async (node) => {
				const { fields } = await (await fetch('/api/records/pins/' + encodeURIComponent(node.dataset.id))).json();
				return fields.x + ',' + fields.y;
			});
			is('the record has the dropped position', stored, moved);
			await tab.reload();
			await pin.waitFor();
			is('the place is saved', await place(), moved);
			await tab.getByRole('button', { name: 'Arrange' }).tap();
			await saved(tab, () => tab.getByRole('button', { name: 'Tidy up' }).tap());
			await tab.getByText('Tidied up.').waitFor();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await tab.getByText('Undone.').waitFor();
			await tab.waitForFunction(([id, expected]) => {
				const node = document.querySelector('[data-id="' + id + '"]');
				if (!node) return false;
				const { e, f } = new DOMMatrixReadOnly(getComputedStyle(node).transform);
				return e + ',' + f === expected;
			}, [await pin.getAttribute('data-id'), moved]);
			is('undo brings the place back', await place(), moved);
			// A key moves a chosen pin too.
			await pin.focus();
			await tab.keyboard.press('Space');
			await saved(tab, () => tab.keyboard.press('ArrowDown'));
			await settled();
			is('a key moved it', (await place()) === moved, false);
			await tab.getByRole('button', { name: 'Done', exact: true }).tap();
			const pins = tab.locator('.svelte-flow__node-pin');
			await pins.first().waitFor();
			const before = await pins.count();
			await tab.getByRole('button', { name: 'Add to the board' }).tap();
			await tab.getByRole('button', { name: 'Line', exact: true }).tap();
			await tab.getByLabel('Your line, or a quote').fill('Start before it is ready');
			// An area with pins stays while the other flows close goals.
			await tab.getByRole('dialog').getByText('Travel', { exact: true }).tap();
			await tab.getByRole('button', { name: 'Add', exact: true }).tap();
			await tab.getByText('Added.').waitFor();
			await tab.getByRole('button', { name: 'Add to the board' }).tap();
			// A photo that is larger than the server takes, so the page must make it smaller.
			await tab.locator('input[type=file]').evaluate(async (input) => {
				const canvas = Object.assign(document.createElement('canvas'), { width: 3000, height: 2000 });
				canvas.getContext('2d').fillRect(0, 0, 900, 900);
				const blob = await new Promise((done) => canvas.toBlob(done, 'image/png'));
				const list = new DataTransfer();
				list.items.add(new File([blob], 'photo.png', { type: 'image/png' }));
				input.files = list.files;
				input.dispatchEvent(new Event('change', { bubbles: true }));
			});
			await tab.getByLabel('Why, in one line').fill('Black on white');
			await tab.locator('.previews canvas').waitFor();
			await tab.getByRole('button', { name: 'Add', exact: true }).tap();
			await tab.getByRole('dialog').waitFor({ state: 'detached' });
			await tab.reload();
			await pins.first().waitFor();
			is('two new pins', await pins.count(), before + 2);
			const drawn = tab.locator('.svelte-flow__node-pin', { hasText: 'Black on white' }).locator('img');
			is('the small copy is stored', await drawn.evaluate(async (img) => { img.loading = 'eager'; await img.decode(); return `${img.naturalWidth} x ${img.naturalHeight}`; }), '480 x 320');
			await tab.getByRole('button', { name: 'Choose', exact: true }).tap();
			await pins.filter({ hasText: 'Black on white' }).tap();
			await pins.filter({ hasText: 'Start before' }).tap();
			await tab.getByRole('button', { name: 'Make a goal from 2' }).tap();
			await tab.getByLabel('What do you want?').fill('Print my own poster');
			await tab.getByLabel('Funding target in euros').fill('150');
			await tab.getByRole('dialog').getByRole('radiogroup', { name: 'When' }).locator('label').nth(1).tap();
			await tab.getByRole('button', { name: 'Save goal' }).tap();
			await tab.getByRole('heading', { level: 1, name: 'Print my own poster' }).waitFor();
			is('both pins came along', await tab.locator('.strip li').count(), 2);
			await tab.getByRole('link', { name: 'Show together on the board' }).tap();
			await tab.getByRole('link', { name: /Print my own poster/ }).waitFor();
			await tab.locator('.svelte-flow__node-pin .chosen').first().waitFor();
			is('both pins stand out', await tab.locator('.svelte-flow__node-pin .chosen').count(), 2);
			await tab.getByRole('link', { name: /Print my own poster/ }).tap();
			await tab.getByRole('link', { name: 'Compare scenarios' }).tap();
			await tab.locator('#funding[open]').waitFor();
			await tab.getByText('Print my own poster', { exact: true }).waitFor();
			const own = tab.getByLabel('Use my own starting amount');
			if (await own.count()) await own.check();
			await tab.getByLabel('Starting amount (€)').fill('1000');
			await tab.getByLabel('Monthly contribution (€)').fill('0');
			await tab.locator('#funding h3').filter({ hasText: /850,00/ }).waitFor();
			await tab.getByRole('checkbox', { name: /Print my own poster/ }).uncheck();
			await tab.locator('#funding h3').filter({ hasText: /1\.000,00/ }).waitFor();
			await tab.getByLabel('Scenario name').fill('Without poster');
			await tab.getByRole('button', { name: 'Save a copy' }).tap();
			await tab.getByText('A · Without poster', { exact: true }).waitFor();
			await tab.locator('#funding').getByRole('checkbox', { name: /Print my own poster/ }).check();
			await tab.getByLabel('Scenario name').fill('With poster');
			await tab.getByRole('button', { name: 'Save a copy' }).tap();
			await tab.getByText('A · With poster', { exact: true }).waitFor();
			await tab.reload();
			await tab.locator('#funding [role="status"]').filter({ hasText: /A minus B\s+−150,00/ }).waitFor();
			await tab.getByText(/Only in A · Print my own poster/).waitFor();
			await tab.getByText(/Portfolio vs plan/).first().tap();
			await tab.getByText(/This manual plan has no linked accounts|Compare this manual start/).first().waitFor();
			await tab.getByRole('button', { name: 'Archive A', exact: true }).tap();
			await tab.getByText('Archived scenarios (1)').tap();
			await tab.getByRole('button', { name: /Restore With poster/ }).tap();
			await tab.getByText('A · With poster', { exact: true }).waitFor();
		},
		async 'review the week card by card'(tab) {
			await tab.goto(`${origin}/life`);
			await tab.getByRole('link', { name: 'Weekly review' }).tap();
			const card = tab.locator('.card:not([inert])');
			const at = (question) => card.getByRole('heading', { name: question }).waitFor();
			const next = () => tab.getByRole('button', { name: 'Next', exact: true }).tap();
			await at('What did you finish?');
			await next();
			await at('What is late?');
			const late = card.getByRole('link', { name: 'Send the invented tax form' });
			await saved(tab, () => card.getByRole('group', { name: /Send the invented tax form/ }).getByRole('button', { name: 'In a week' }).tap());
			await card.getByText('Nothing is left here.').waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo', exact: true }).tap());
			await late.waitFor();
			await next();
			await at('Does the week fit?');
			await card.getByText('Day by day').waitFor();
			await saved(tab, () => card.getByLabel('Time for Write to the invented boat club').selectOption({ label: '30 min' }));
			await card.getByText('1 h 15 min', { exact: true }).waitFor();
			await next();
			await at('What moves your goals?');
			await card.getByLabel('Next step for Climb twice a week').fill('Find a partner');
			await saved(tab, () => card.getByRole('button', { name: 'Add' }).tap());
			await card.getByRole('checkbox', { name: 'Finish Find a partner' }).waitFor({ state: 'attached' });
			await next();
			await at('Which project is stuck?');
			await card.getByLabel('Next step for Repair the old radio').fill('Test the tubes');
			await saved(tab, () => card.getByRole('button', { name: 'Save' }).tap());
			await card.getByText('Nothing is left here.').waitFor();
			await next();
			await at('Which idea gets a try?');
			await saved(tab, () => card.getByRole('group', { name: /A shelf that folds away/ }).getByRole('button', { name: 'Make a task' }).tap());
			await card.getByText('Nothing is left here.').waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo', exact: true }).tap());
			await card.getByRole('link', { name: 'A shelf that folds away' }).waitFor();
			await next();
			await at('Go or not?');
			const fair = card.getByRole('group', { name: /Harbour design fair/ });
			is('a Maybe is not offered twice', await fair.getByRole('button').count(), 2);
			await saved(tab, () => fair.getByRole('button', { name: 'Go', exact: true }).tap());
			await card.getByText('Nothing is left here.').waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo', exact: true }).tap());
			await fair.waitFor();
			await next();
			await at('Are you ready to go?');
			await next();
			await at('What needs a look?');
			await card.getByText(/Projects with security findings/).tap();
			await card.getByRole('link', { name: 'Review security findings' }).waitFor();
			await next();
			await at('Have you seen every change?');
			await saved(tab, () => tab.getByRole('button', { name: 'Mark reviewed' }).tap());
			await at('Reviewed');
			// The button comes with the new data. A reload before that would stop its request.
			await tab.getByRole('button', { name: 'Undo review' }).waitFor();
			// The address keeps the card, so a way back from a link lands on it.
			await tab.reload();
			await at('Have you seen every change?');
			await card.getByText(/^Nothing changed since/).waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo review' }).tap());
			await card.getByText(/changes since .* the last seven days/).waitFor();
		},
		async 'stay on the next card when the browser moves the row back'(tab) {
			await tab.goto(`${origin}/life/week`);
			await tab.locator('.track.ready').waitFor();
			// On a busy device the smooth scroll starts late, and the browser can snap to the card before. That is no swipe.
			await tab.evaluate(() => {
				const track = document.querySelector('.track');
				let times = 2;
				track.addEventListener('scroll', () => {
					if (times && track.scrollLeft > track.clientWidth / 2) (times--, track.scrollTo({ left: 0, behavior: 'instant' }));
				});
			});
			await tab.getByRole('button', { name: 'Next', exact: true }).tap();
			await tab.waitForTimeout(1200);
			is('the card', await tab.locator('.card:not([inert]) h2').innerText(), 'What is late?');
			is('the row rests on it', await tab.locator('.card:not([inert])').evaluate((card) => Math.abs(card.offsetLeft - card.parentElement.children[0].offsetLeft - card.parentElement.scrollLeft) <= 2), true);
		},
		async 'work on a goal'(tab) {
			await tab.goto(`${origin}/life`);
			const step = tab.getByRole('checkbox', { name: 'Finish Book the first two huts' });
			await saved(tab, () => tab.locator('label', { has: step }).tap());
			await tab.getByText('Done: “Book the first two huts”.').waitFor();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await step.waitFor({ state: 'attached' });
			await tab.getByRole('link', { name: 'Speak a third language' }).tap();
			await tab.getByRole('button', { name: 'Focus', exact: true }).tap();
			await tab.getByRole('heading', { name: 'Three are in focus. Which one waits?' }).waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Climb twice a week' }).tap());
			await tab.getByRole('button', { name: 'In focus' }).waitFor();
			await tab.getByLabel('New step').fill('Find a teacher');
			await saved(tab, () => tab.getByRole('button', { name: 'Add', exact: true }).first().tap());
			await tab.getByRole('link', { name: 'Find a teacher' }).waitFor();
			await tab.goto(`${origin}/life`);
			is('three in focus', await tab.locator('.focus > li').count(), 3);
			is('the new one is there', await tab.locator('.focus').getByText('Find a teacher').count(), 1);
		},
		async 'look back at the year'(tab) {
			await tab.goto(`${origin}/life`);
			await tab.getByRole('link', { name: /^Look back at/ }).tap();
			await tab.getByRole('button', { name: 'Let go' }).waitFor();
			const title = tab.getByRole('heading', { level: 1 });
			const first = await title.innerText();
			await tab.getByRole('button', { name: 'Let go' }).tap();
			await tab.getByText('1 goal left').waitFor();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await tab.getByText('2 goals left').waitFor();
			is('undo shows it again', await title.innerText(), first);
			await tab.getByRole('button', { name: 'Reword' }).tap();
			await tab.getByRole('textbox').fill('Run for the joy of it');
			// Two minutes in another app load the page again. That must not take the words away.
			await away(tab, '/life/review');
			is('typed words stay', await tab.getByRole('textbox').inputValue(), 'Run for the joy of it');
			await tab.getByRole('button', { name: 'Keep it' }).tap();
			await tab.getByText('1 goal left').waitFor();
			await tab.getByRole('button', { name: 'Done' }).tap();
			await tab.getByRole('heading', { level: 1, name: / is sorted$/ }).waitFor();
			await tab.goto(`${origin}/life`);
			await tab.getByRole('link', { name: 'Run for the joy of it' }).waitFor();
		},
		async 'log a wish from the shop and take it back'(tab) {
			await tab.goto(`${origin}/gear`, { waitUntil: 'networkidle' });
			await tab.getByRole('button', { name: 'Search', exact: true }).first().click();
			await tab.getByRole('option', { name: 'New wish' }).tap();
			const form = tab.getByRole('dialog', { name: 'New wish' });
			await form.getByLabel('Name', { exact: true }).fill('Invented kettle');
			is('the page of the form', new URL(tab.url()).pathname, '/gear/wishlist');
			await form.getByLabel('Shop link').fill('https://shop.example/kettle');
			await form.getByLabel('Price in euros').fill('24,50');
			await saved(tab, () => form.getByRole('button', { name: 'Save' }).tap());
			await tab.getByText('Added “Invented kettle”.').waitFor();
			const row = tab.locator('main li', { has: tab.getByRole('link', { name: 'Invented kettle' }) });
			await row.getByText('€24.50').waitFor();
			await row.getByRole('link', { name: 'shop.example' }).waitFor();
			await saved(tab, () => tab.getByRole('button', { name: 'Undo' }).tap());
			await row.waitFor({ state: 'detached' });
			await tab.getByRole('button', { name: 'New wish' }).waitFor();
		},
		async 'decide on wishes'(tab) {
			await tab.goto(`${origin}/gear/wishlist`);
			await tab.getByRole('link', { name: 'Decide on 2 wishes' }).tap();
			await tab.getByRole('heading', { name: 'Reading Lamp' }).waitFor();
			await tab.getByRole('button', { name: 'Drop' }).tap();
			await tab.getByRole('heading', { name: 'Trail Tent' }).waitFor();
			await tab.getByRole('button', { name: 'Undo' }).tap();
			await tab.getByRole('heading', { name: 'Reading Lamp' }).waitFor();
			await tab.getByRole('button', { name: 'Skip' }).tap();
			await tab.getByRole('heading', { name: 'Trail Tent' }).waitFor();
			await tab.getByRole('button', { name: 'Buy next' }).tap();
			await tab.getByText('You skipped 1 wish.').waitFor();
			await tab.getByRole('button', { name: 'Go through them again' }).tap();
			await tab.getByRole('button', { name: 'Later' }).tap();
			await tab.getByText('Every wish has a decision.').waitFor();
			await tab.goto(`${origin}/gear/wishlist`);
			await tab.getByText('Trail Tent').waitFor();
			is('no open wish', await tab.getByRole('link', { name: /^Decide on/ }).count(), 0);
		},
		async 'review holdings'(tab) {
			await tab.goto(`${origin}/finance/investments`);
			const review = tab.getByRole('checkbox', { name: /Over limit or step reached/ });
			await review.check();
			await tab.getByText(/above the company limit/).waitFor();
			is('only the holding to review', await tab.locator('details.holding').count(), 1);
			is('a single result is open', await tab.locator('details.holding[open]').count(), 1);
			await review.uncheck();
			await tab.locator('#holding-harbor-etf').waitFor();
		},
		async 'check my own investment rules'(tab) {
			await tab.goto(`${origin}/finance/investments`);
			const rules = tab.getByRole('region', { name: /^Your rules/ });
			const step = rules.getByRole('listitem').filter({ hasText: /Northwind Corp at or above 145,00/ });
			await step.getByText('Needs a look').waitFor();
			await step.getByText('Since the week of 14 Dec 2026').waitFor();
			await rules.getByText(/1 cannot say/).tap();
			await rules.getByText('No tax entry for 2026').waitFor();
			await rules.getByText('guide.toml, band_pp').waitFor();
			await step.getByRole('link').tap();
			await tab.getByRole('heading', { name: 'Price steps' }).waitFor();
			const month = tab.getByRole('region', { name: "This month's money" });
			await month.getByRole('heading', { name: 'Next: The loss you accept' }).waitFor();
			await month.getByText(/^Waits for this: this month’s amounts/).waitFor();
			is('no amount without a policy', /€/.test(await month.innerText()), false);
			await tab.getByText('What a sale would mean').tap();
			await tab.getByRole('row', { name: /^Tax 132/ }).waitFor();
			await tab.getByLabel('Position', { exact: true }).selectOption({ label: 'Harbor World ETF' });
			await tab.getByText('Cannot say. The cost of the holding is unknown.').waitFor();
			is('no order from the page', await tab.getByRole('button', { name: /buy|sell|order|transfer|pay/i }).count(), 0);
		},
		async 'read the portfolio chart'(tab) {
			await tab.goto(`${origin}/finance/investments`);
			const portfolio = tab.getByRole('region', { name: 'Portfolio', exact: true });
			const date = portfolio.getByRole('slider', { name: 'Date in the chart' });
			await portfolio.getByText('28 Dec 2026 · Securities and broker cash').waitFor();
			// A finger on the left end of the line shows the first reading, and the way back.
			await portfolio.locator('.plot').tap({ position: { x: 8, y: 60 } });
			await portfolio.getByText('6 Nov 2026 · Securities and broker cash').waitFor();
			await portfolio.getByRole('button', { name: 'Later reading' }).tap();
			is('one reading further', await date.getAttribute('aria-valuetext').then((t) => t.slice(0, 11)), '13 Nov 2026');
			await portfolio.getByRole('button', { name: 'Latest' }).tap();
			await portfolio.getByText('28 Dec 2026 · Securities and broker cash').waitFor();
			await tab.getByRole('link', { name: /^Records/ }).tap();
			await tab.getByRole('slider', { name: 'Date in the value chart' }).waitFor({ state: 'attached' });
			await tab.getByRole('link', { name: 'View 28 Nov 2026 on chart' }).tap();
			await portfolio.getByText('28 Nov 2026 · Securities and broker cash').waitFor();
			await tab.getByText('Portfolio mix').tap();
			await tab.getByText('Plan for your goals').tap();
			await tab.locator('#allocation-title:not([open])').waitFor();
			is('one part is open at a time', await tab.locator('details[name="closer"][open]').count(), 1);
		},
		async 'weigh an investment idea'(tab) {
			await tab.goto(`${origin}/finance/investments`);
			const ideas = tab.getByRole('region', { name: /^Ideas/ });
			const mix = tab.getByRole('region', { name: 'Try a mix' });
			await ideas.getByText('More ships').tap();
			await ideas.getByRole('heading', { name: 'You hold 57.1%' }).waitFor();
			await ideas.getByText('Fell more than world shares in 2 of 3 falls. The deepest: −60% in 2007–09.').waitFor();
			await ideas.getByRole('button', { name: 'Try a mix' }).tap();
			await mix.getByRole('row', { name: /^2020 −30% −40% −31%/ }).waitFor();
			await mix.getByRole('slider', { name: 'Share' }).fill('20');
			await mix.getByRole('row', { name: /^2020 −30% −40% −32%/ }).waitFor();
			await mix.getByLabel('Beside world shares').selectOption({ label: 'Wind and solar parks' });
			// A fund that did not exist yet was not calm.
			await mix.getByRole('row', { name: /^2007–09 −50% – –/ }).waitFor();
			// The address keeps the mix, so a reload shows the same one.
			await tab.waitForURL(/theme=parks&share=20/);
			await tab.reload();
			await mix.getByRole('row', { name: /^2007–09 −50% – –/ }).waitFor();
			is('the share after a reload', await mix.getByRole('slider', { name: 'Share' }).inputValue(), '20');
			await ideas.getByRole('button', { name: 'Add an idea' }).tap();
			const sheet = tab.getByRole('dialog');
			await sheet.getByLabel('Name').fill('An invented harbour');
			await sheet.getByText('In the plan').tap();
			await sheet.getByLabel('What would prove me wrong').fill('Fewer ships');
			await sheet.getByRole('button', { name: 'Save' }).tap();
			await ideas.getByText('Saved.').waitFor();
			// The saved idea is open, and its state changes in place.
			await ideas.getByText('Fewer ships').waitFor();
			await ideas.getByRole('group', { name: 'State of An invented harbour' }).getByText('Looking').tap();
			await ideas.getByText('An invented harbour: looking.').waitFor();
			// A sheet that closes without a save keeps the words.
			await ideas.getByRole('button', { name: 'Change An invented harbour' }).tap();
			await sheet.getByLabel('Why').fill('Half a thought');
			await tab.keyboard.press('Escape');
			await sheet.waitFor({ state: 'detached' });
			await ideas.getByRole('button', { name: 'Change An invented harbour' }).tap();
			is('the words after a closed sheet', await sheet.getByLabel('Why').inputValue(), 'Half a thought');
			await sheet.getByLabel('Why').fill('');
			await tab.keyboard.press('Escape');
			await sheet.waitFor({ state: 'detached' });
			// Another device changes the idea while the sheet is open. The second try counts.
			await ideas.getByRole('button', { name: 'Change An invented harbour' }).tap();
			await tab.evaluate(async () => {
				const { ideas } = await (await fetch('/api/finance/ideas')).json();
				const { id, revision, savedAt, ...idea } = ideas.find((i) => i.name === 'An invented harbour');
				await fetch('/api/finance/ideas', { method: 'PUT', headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' }, body: JSON.stringify({ id, revision, idea: { ...idea, against: 'From another device' } }) });
			});
			await sheet.getByLabel('What speaks against it').fill('Typed here');
			await sheet.getByRole('button', { name: 'Save' }).tap();
			await sheet.getByText('Another device changed this idea.').waitFor();
			await sheet.getByRole('button', { name: 'Save' }).tap();
			await ideas.getByText('Typed here').waitFor();
			await ideas.getByRole('button', { name: 'Change An invented harbour' }).tap();
			await sheet.getByRole('button', { name: 'Remove' }).tap();
			await ideas.getByText('An invented harbour is removed.').waitFor();
			await ideas.getByRole('button', { name: 'Undo' }).tap();
			await ideas.getByText('Undone.').waitFor();
			await ideas.getByText('An invented harbour').waitFor();
			await tab.reload();
			await ideas.getByText('An invented harbour').waitFor();
			is('no order from an idea', await tab.getByRole('button', { name: /buy|sell|order|transfer|pay/i }).count(), 0);
		},
		async 'follow an investment from its sector to its idea'(tab) {
			await tab.goto(`${origin}/finance/investments`, { waitUntil: 'networkidle' });
			const depends = tab.getByRole('region', { name: 'What I depend on' });
			await depends.getByText('shipping').tap();
			await depends.getByRole('link', { name: 'Harbor ETF' }).first().tap();
			const holding = tab.locator('#holding-harbor-etf');
			// A change from another device leaves the open holding open.
			await tab.evaluate(() =>
				fetch('/api/finance/ideas', { method: 'PUT', headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' }, body: JSON.stringify({ id: crypto.randomUUID(), revision: null, idea: { name: 'From elsewhere', state: 'looking' } }) })
			);
			await tab.getByText('From elsewhere').first().waitFor();
			await holding.getByRole('link', { name: 'Your idea: More ships' }).tap();
			await tab.locator('details[id^="idea-"][open]').getByRole('link', { name: /^Harbor ETF/ }).tap();
			await holding.getByRole('button', { name: 'Shipping in past falls' }).tap();
			const mix = tab.getByRole('region', { name: 'Try a mix' });
			is('the theme of the holding', await mix.getByLabel('Beside world shares').inputValue(), 'shipping');
			// Back returns to the page and not to Finance.
			await tab.goBack();
			is('after Back', new URL(tab.url()).pathname, '/finance/investments');
			// The search finds an idea and opens it.
			await tab.keyboard.press('ControlOrMeta+k');
			await tab.getByRole('combobox', { name: /^Search/ }).fill('wind and solar');
			await tab.getByRole('dialog', { name: 'Search' }).getByRole('option', { name: /Wind and solar parks/ }).tap();
			await tab.locator('details[id^="idea-"][open]').getByText('Wind and solar parks').first().waitFor();
			await tab.keyboard.press('ControlOrMeta+k');
			await tab.getByRole('combobox', { name: /^Search/ }).fill('new investment');
			await tab.getByRole('dialog', { name: 'Search' }).getByRole('option', { name: /New investment idea/ }).tap();
			await tab.getByRole('dialog', { name: 'New idea' }).waitFor();
		},
		async 'make an investment plan'(tab) {
			await tab.goto(`${origin}/finance`);
			await tab.getByRole('link', { name: 'Investment plan: The loss you accept' }).tap();
			await tab.getByRole('button', { name: 'Decide it now' }).tap();
			const next = tab.getByRole('button', { name: 'Next' });
			await tab.getByLabel(/How many euros/).fill('9000');
			is('falls over the limit', await tab.getByText('Over your limit').count(), 2);
			await next.tap();
			// Later keeps the answer and names the next question.
			await tab.getByRole('button', { name: 'Later', exact: true }).tap();
			await tab.getByRole('heading', { name: 'Next: What the money is for' }).waitFor();
			await tab.getByRole('button', { name: 'Go on' }).tap();
			await tab.getByLabel('What is the money for?').fill('A house');
			await tab.getByLabel('Needed by').fill('2045-01-01');
			await next.tap();
			await tab.getByLabel('Living costs a month').fill('1200');
			await tab.getByLabel('Months the reserve should last').fill('6');
			await tab.getByLabel('To invest each month').fill('500');
			await tab.getByLabel('Percent of part 1').fill('70');
			await tab.getByLabel('Percent of part 2').fill('20');
			await next.tap();
			await tab.getByText('The parts add up to 90%. They need 100%.').waitFor();
			await tab.getByLabel('Percent of part 2').fill('30');
			await next.tap();
			// An answer that is gone after Back is the next question again.
			await tab.getByRole('button', { name: 'Back' }).tap();
			await tab.getByLabel('To invest each month').fill('');
			await tab.getByRole('button', { name: 'Later', exact: true }).tap();
			await tab.getByRole('heading', { name: 'Next: Monthly amount and split' }).waitFor();
			await tab.getByRole('button', { name: 'Go on' }).tap();
			await tab.getByLabel('To invest each month').fill('500');
			await next.tap();
			await tab.getByRole('button', { name: 'Show my plan' }).tap();
			await tab.getByText(/tolerable_loss_eur = 9000/).waitFor();
			await tab.getByText('Saved. You can go on with another device.').waitFor();
			// A reload can come after the homelab has the draft and before this tab knows it. That is not another device.
			await tab.getByRole('button', { name: 'Back' }).tap();
			await tab.route('**/api/finance/draft', async (route) => {
				if (route.request().method() !== 'PUT') return route.fallback();
				await route.fetch();
			});
			await tab.getByLabel('Institution 1', { exact: true }).fill('Invented bank');
			await tab.getByRole('button', { name: 'Show my plan' }).tap();
			while (!(await (await tab.request.get(`${origin}/api/finance/draft`)).text()).includes('Invented bank')) await tab.waitForTimeout(50);
			await tab.unroute('**/api/finance/draft');
			await tab.reload();
			await tab.getByText('Saved. You can go on with another device.').waitFor();
			is('no other device', await tab.getByText('Another device changed the draft.').count(), 0);
			await tab.getByText(/"bonds" = 30/).waitFor();
			// A new context stands for another device: it has no storage of this one.
			const plan = tab.url();
			const device = await browser.newContext({ viewport: { width: 1200, height: 900 } });
			try {
				const other = await device.newPage();
				await other.goto(plan);
				await other.getByRole('button', { name: 'Show my plan' }).click();
				await other.getByText(/"bonds" = 30/).waitFor();
				is('the page itself holds no amount', (await (await tab.request.get(plan)).text()).includes('A house'), false);
				// Both change it. The second one must choose.
				const reserve = async (on, value) => {
					await on.getByRole('button', { name: 'Back' }).click();
					await on.getByRole('button', { name: 'Back' }).click();
					await on.getByLabel('Reserve you have now').fill(value);
					await on.getByRole('button', { name: 'Next' }).click();
				};
				await reserve(other, '4000');
				await other.getByText('Saved. You can go on with another device.').waitFor();
				await reserve(tab, '5000');
				await tab.getByText('Another device changed the draft.').waitFor();
				await tab.getByRole('button', { name: 'Keep this one' }).tap();
				await tab.getByText('Saved. You can go on with another device.').waitFor();
				await other.reload();
				await other.getByRole('button', { name: 'Show my plan' }).click();
				await other.getByText(/cash_reserve = 5000/).waitFor();
				await other.getByRole('button', { name: 'Discard' }).click();
				await other.getByRole('button', { name: 'Decide it now' }).waitFor();
			} finally {
				await device.close();
			}
			await tab.reload();
			await tab.getByRole('button', { name: 'Decide it now' }).waitFor();
		},
		async 'follow a package from Security'(tab) {
			await tab.goto(`${origin}/security`);
			await tab.getByRole('link', { name: /Explore .*package/ }).tap();
			const graph = tab.getByRole('group', { name: 'alpha and what it connects to' });
			await graph.getByText('Reported here').waitFor();
			await tab.getByText('Scan details').tap();
			await tab.getByText(/GHSA-alpha/).waitFor();
			const versions = tab.getByRole('navigation', { name: 'Installed versions' });
			await versions.getByText('1.1.0').tap();
			await tab.waitForURL(/version=1.1.0/);
			await graph.getByText('Reported here').waitFor({ state: 'detached' });
			await graph.locator('[data-id="mac:This Mac"]').waitFor();
			await versions.getByText('All versions').tap();
			await graph.locator('[data-id="project:own/auto"]').tap();
			await tab.getByRole('group', { name: 'auto and what it connects to' }).waitFor();
			await tab.goto(`${origin}/tools/packages`);
			await tab.getByText('Multiple versions').tap();
			await tab.waitForURL(/state=mixed/);
			await tab.getByText('2 places · 2 known versions').tap();
			await tab.getByRole('link', { name: '1.0.0', exact: true }).tap();
			await tab.waitForURL(/version=1.0.0/);
			await graph.getByText('Reported here').waitFor();
			await graph.locator('[data-id="project:own/auto"]').tap();
			const project = tab.getByRole('group', { name: 'auto and what it connects to' });
			await project.locator('[data-id="technology:Alpha/UI"]').tap();
			await tab.getByRole('group', { name: 'Alpha/UI and what it connects to' }).waitFor();
			await tab.reload();
			await tab.getByRole('link', { name: 'Back to alpha · 1.0.0' }).tap();
			await tab.waitForURL(/version=1.0.0/);
			await graph.getByText('Reported here').waitFor();
		},
		async 'plan a room'(tab) {
			await tab.goto(`${origin}/rooms/Demo%20flat/2026-01-31_1830`);
			is('no photoreal view without a splat', await tab.getByRole('radio', { name: 'Splat', exact: true }).count(), 0);
			await tab.getByText('Model', { exact: true }).tap();
			const stage = tab.locator('.stage[data-look="model"][data-ready]');
			await stage.waitFor();
			await tab.getByRole('button', { name: 'Walk inside' }).tap();
			await tab.getByRole('button', { name: 'From outside' }).tap();
			// Tap along the middle until something is there.
			const { width, height } = await stage.boundingBox();
			const title = tab.locator('.side h2').first();
			for (let y = 0.25; y < 0.75 && (await title.textContent()).startsWith('In the room'); y += 0.05)
				await stage.tap({ position: { x: width / 2, y: height * y } });
			is('a tap selects a piece in 3D', /^(Table|Sofa)$/.test(await title.textContent()), true);
			await tab.getByText('Compare at this spot').tap();
			await tab.getByLabel('Compare furniture').selectOption('g-shelf');
			await tab.locator('.side details [role="status"]').waitFor();
			is('shelf leaves room above', await tab.getByRole('row', { name: /Ceiling \(est\.\)/i }).locator('td').last().textContent(), '70');
			await tab.getByRole('button', { name: 'See outline on plan' }).click();
			await tab.locator('polygon.alternative').waitFor();
			is('comparison does not move furniture', await tab.getByRole('button', { name: 'Undo' }).count(), 0);
			await tab.getByLabel('A wish or an item with a size').selectOption({ index: 1 });
			const walls = tab.getByRole('group', { name: 'Free along a wall' });
			is('a wish starts at a free wall', await walls.getByRole('button').first().getAttribute('aria-pressed'), 'true');
			await walls.getByRole('button').nth(1).tap();
			is('a tap moves it', await walls.getByRole('button').nth(1).getAttribute('aria-pressed'), 'true');
			is('without a problem', await tab.getByRole('region', { name: 'Problems' }).count(), 0);
			await tab.getByLabel('Name', { exact: true }).last().fill('Invented layout');
			await saved(tab, () => tab.getByRole('button', { name: 'Save', exact: true }).click());
			// The app opens the saved layout by itself.
			await tab.waitForURL(/layout=/);
			await tab.goto(`${origin}/rooms/Demo%20flat/2026-01-31_1830`);
			await tab.getByRole('list', { name: 'All layouts' }).getByText('Invented layout').waitFor();
			await tab.getByRole('link', { name: 'Side by side' }).tap();
			await tab.waitForURL(/with=/);
			is('two rooms', await tab.locator('.stage').count(), 2);
			for (const i of [0, 1]) await tab.locator('.stage[data-ready]').nth(i).waitFor();
			is('the cost of each side', (await tab.getByRole('row', { name: /^Cost/ }).locator('td').allTextContents()).join(), '€0,€149');
			await tab.getByLabel('First layout').selectOption({ label: 'Invented layout' });
			await tab.waitForURL(/layout=/);
			await tab.getByRole('row', { name: 'Cost €149 €149' }).waitFor();
			await tab.getByRole('button', { name: 'Walk inside' }).tap();
			await tab.getByRole('button', { name: 'From outside' }).waitFor();
			await tab.getByRole('link', { name: 'Invented layout' }).first().tap();
			await tab.getByRole('heading', { level: 1, name: 'Invented layout' }).waitFor();
		}
	};
	/**
	 * Waits for an answer that a later step causes. When that step fails, this wait fails too, with nobody listening yet. Without the
	 * empty `catch` that would end the whole run, and no report would name the flow.
	 */
	function answerOf(tab, matches) {
		const answer = tab.waitForResponse(matches);
		answer.catch(() => {});
		return answer;
	}
	/** Does something and waits for the answer of the app to its write. */
	async function saved(tab, act) {
		const answer = answerOf(tab, (r) => r.request().method() !== 'GET' && r.url().startsWith(`${origin}/api/`));
		await act();
		is('the status of the write', (await answer).status(), 200);
	}

	/** Like the packing below, this needs the service worker. */
	const offlineGoals = async () => {
		const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
		try {
			const tab = await context.newPage();
			tab.setDefaultTimeout(TIMEOUT);
			await tab.goto(`${origin}/life`);
			await tab.waitForFunction(() => !!navigator.serviceWorker.controller);
			await tab.reload();
			const step = tab.getByRole('checkbox', { name: 'Finish Book the first two huts' });
			await step.waitFor({ state: 'attached' });
			/** What the device holds: the steps of the first goal and the number of pictures. */
			const held = () => tab.evaluate(async () => {
				const copy = await caches.match('/api/life/offline');
				const keys = (await Promise.all((await caches.keys()).map(async (key) => (await caches.open(key)).keys()))).flat();
				return { goals: copy ? (await copy.json()).goals : null, pictures: keys.filter(({ url }) => url.includes('/api/life/pictures/')).map(({ url }) => url.slice(url.lastIndexOf('/') + 1)) };
			});
			const until = async (what, test) => {
				const end = Date.now() + TIMEOUT;
				while (!test(await held())) {
					if (Date.now() >= end) throw new Error(`The copy never had ${what}`);
					await tab.waitForTimeout(100);
				}
			};
			// The map has the pictures of its trips there too.
			const wanted = ({ goals }) => (goals ?? []).map(({ picture }) => picture).filter(Boolean).map((id) => `${id}?size=small`);
			await until('its pictures', (copy) => wanted(copy).length > 0 && wanted(copy).every((name) => copy.pictures.includes(name)));
			is('only small pictures', (await held()).pictures.every((name) => name.endsWith('?size=small')), true);
			const goal = (await held()).goals.find(({ name }) => name === 'Cross the high route in summer');
			await context.setOffline(true);
			await tab.goto(`${origin}/life/goals/${goal.id}`);
			await tab.getByRole('link', { name: /Try live/ }).waitFor();
			await tab.getByText(/ago\)/).first().waitFor();
			await tab.getByText(goal.why).waitFor();
			is('the picture shows', await tab.locator(`[id="${goal.id}"] img`).evaluate(async (img) => (await img.decode(), img.naturalWidth > 0)), true);
			await tab.getByRole('link', { name: 'Trips', exact: true }).click();
			await tab.waitForURL(`${origin}/trips/offline`);
			await tab.getByRole('link', { name: 'Life', exact: true }).click();
			await tab.waitForURL(`${origin}/life/offline`);
			await tab.getByText(goal.name).first().waitFor();
			await context.setOffline(false);
			await tab.getByRole('link', { name: /Try live/ }).click();
			await tab.waitForURL(`${origin}/life`);
			await context.addCookies([{ name: 'demo_denied', value: '1', url: origin }]);
			is('revoked', await tab.evaluate(async () => (await fetch('/api/life/offline')).status), 403);
			is('copy gone', JSON.stringify(await held()), '{"goals":null,"pictures":[]}');
		} catch (error) {
			problems.push({ path: 'offline goals', view: engine, problem: error.message.split('\n').slice(0, 3).join(' ') });
		} finally {
			await context.close();
		}
	};
	/** The pages that stay readable without a network, each as the server gave it last. */
	const offlinePages = async () => {
		const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
		try {
			const tab = await context.newPage();
			tab.setDefaultTimeout(TIMEOUT);
			await tab.goto(`${origin}/explore/map`);
			await tab.waitForFunction(() => !!navigator.serviceWorker.controller);
			const held = () => tab.evaluate(async () => {
				const keys = (await Promise.all((await caches.keys()).map(async (key) => (await caches.open(key)).keys()))).flat().map(({ url }) => new URL(url).pathname);
				return ['/explore/map', '/atlas', '/projects', '/gear', '/gear/wishlist'].filter((path) => keys.includes(path) && keys.includes(`${path}/__data.json`)).length;
			});
			const end = Date.now() + TIMEOUT;
			while ((await held()) < 5) {
				if (Date.now() >= end) throw new Error('The device never had all pages');
				await tab.waitForTimeout(100);
			}
			const lost = tab.getByText(/^No connection\. This page is from/);
			is('a live page says nothing', await lost.count(), 0);
			await context.setOffline(true);
			// Another address of the same page opens the same copy.
			await tab.goto(`${origin}/explore/map?mode=trips`);
			await tab.locator('[data-ready]').waitFor();
			await lost.waitFor();
			await tab.getByRole('button', { name: 'More' }).tap();
			await tab.getByRole('dialog').getByRole('link', { name: 'Atlas' }).tap();
			await tab.getByRole('heading', { level: 1, name: 'Atlas' }).waitFor();
			await lost.waitFor();
			await tab.getByRole('link', { name: 'Trips', exact: true }).click();
			await tab.waitForURL(`${origin}/trips/offline`);
			await tab.goto(`${origin}/gear/wishlist`);
			await tab.getByText('Oak Shelf').first().waitFor();
			await lost.waitFor();
			is('no new wish without the server', await tab.getByRole('button', { name: 'New wish' }).count(), 0);
			await tab.goto(`${origin}/atlas`);
			await lost.waitFor();
			await context.setOffline(false);
			await lost.waitFor({ state: 'detached' });
			await context.addCookies([{ name: 'demo_denied', value: '1', url: origin }]);
			is('revoked', await tab.evaluate(async () => (await fetch('/atlas/__data.json')).status), 403);
			is('copies gone', await held(), 0);
		} catch (error) {
			problems.push({ path: 'offline pages', view: engine, problem: error.message.split('\n').slice(0, 3).join(' ') });
		} finally {
			await context.close();
		}
	};
	const matches = (name) => name.toLowerCase().includes(filter.toLowerCase());
	const pending = Object.entries(flows).filter(([name]) => matches(name));
	const count = pending.length;
	// Each flow needs a separate browser context. Retire one before starting the next.
	async function run([name, flow]) {
		const report = (problem) => problems.push({ path: name, view: engine, problem });
		const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
		try {
			await context.route('**/*', (route) => {
				const url = new URL(route.request().url());
				if (url.origin === origin) return route.continue();
				if (url.href.startsWith('https://maps.googleapis.com/maps/api/js?')) return route.fulfill({ contentType: 'text/javascript', body: google });
				report(`asks another origin: ${url.origin}`);
				return route.abort();
			});
			const tab = await context.newPage();
			tab.setDefaultTimeout(TIMEOUT);
			tab.on('pageerror', (error) => report(`uncaught error: ${error.message}`));
			await flow(tab);
		} catch (error) {
			report(error.message.split('\n').slice(0, 3).join(' '));
		} finally {
			await context.close();
		}
	}
	// These look at the whole trip and at every record, so a change of another flow would break them. They go first, one after the other.
	// The new wish goes away at the end, but until then it is one more to decide on.
	const alone = ['see a trip together', 'review the week card by card', 'log a wish from the shop and take it back'];
	for (const name of alone) {
		if (!(name in flows)) throw new Error(`No flow is called “${name}”.`);
		const at = pending.findIndex(([one]) => one === name);
		if (at >= 0) await run(pending.splice(at, 1)[0]);
	}
	await Promise.all(Array.from({ length: Math.min(count, workers) }, async () => {
		while (pending.length) await run(pending.shift());
	}));
	if (matches('offline goals')) await offlineGoals();
	if (matches('offline pages')) await offlinePages();
	const more = Number(matches('offline goals')) + Number(matches('offline pages'));
	if (!matches('offline packing')) return { count: count + more, problems };
	// A reload here was cancelled a few times and never in a run alone. So a failure says what the page loaded.
	const loads = [];
	// Run after the other flows: a tick changes the same trip without changing its revision.
	const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
	try {
		const tab = await context.newPage();
		tab.setDefaultTimeout(TIMEOUT);
		const began = Date.now();
		const note = (what, url) => loads.push(`${Date.now() - began} ms ${what} ${new URL(url).pathname}`);
		tab.on('request', (request) => request.isNavigationRequest() && note('opens', request.url()));
		tab.on('requestfailed', (request) => note('lost', request.url()));
		await tab.goto(`${origin}${trip}?view=packing`);
		await tab.waitForFunction(() => !!navigator.serviceWorker.controller);
		const tick = tab.getByRole('checkbox', { name: 'Wash Bag' });
		await saved(tab, () => tick.check());
		const cached = () => tab.evaluate(async () => {
			const response = await caches.match('/api/trips/offline');
			return response && (await response.json()).trip.packing.some((item) => item.item_id === 'g-wash' && item.packed);
		});
		const end = Date.now() + TIMEOUT;
		while (!(await cached())) {
			if (Date.now() >= end) throw new Error('The saved tick never reached the cache');
			await tab.waitForTimeout(100);
		}
		note('offline', tab.url());
		await context.setOffline(true);
		await tab.reload();
		await tab.getByRole('link', { name: /Try live/ }).waitFor();
		await tab.getByText('Packing', { exact: true }).first().click();
		await tick.waitFor();
		const large = await tab.evaluate(async () => {
			const all = await Promise.all((await caches.keys()).map(async (key) => (await caches.open(key)).matchAll()));
			return (await Promise.all(all.flat().map((r) => r.blob()))).filter((b) => b.size > 1_200_000).length;
		});
		is('the 3D code stays out of the offline copy', large, 0);
		is('offline tick', await tick.isChecked(), true);
		is('read-only', await tick.isDisabled(), true);
		is('the copy knows no places', await tab.getByText('By place', { exact: true }).count(), 0);
		await context.setOffline(false);
		await tab.getByRole('link', { name: /Try live/ }).click();
		await tab.waitForURL(origin + trip);
		await context.addCookies([{ name: 'demo_denied', value: '1', url: origin }]);
		is('revoked', await tab.evaluate(async () => (await fetch('/api/trips/offline')).status), 403);
		is('copy gone', await cached(), undefined);
	} catch (error) {
		problems.push({ path: 'offline packing', view: engine, problem: [...error.message.split('\n').slice(0, 3), ...loads].join(' · ') });
	} finally {
		await context.close();
	}
	return { count: count + 1 + more, problems };
}
