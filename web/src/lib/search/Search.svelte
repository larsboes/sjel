<script lang="ts">
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { Answers } from '#lib/memory/browser.svelte.js';
	import { counted } from '#lib/ui/text.js';
	import { applyTheme, currentTheme } from '#lib/ui/theme.js';
	import type { Area } from './areas.js';
	import { find, type Entry, type Found, type Kind } from './match.js';

	/** The search over pages, trips, goals, tasks, gear, places and projects, with a few actions. It never lists people. */
	let { areas }: { areas: Area[] } = $props();
	const uid = $props.id();
	const PATH = '/api/search';
	const HEADINGS: Record<Kind, string> = { action: 'Actions', page: 'Pages', trip: 'Trips', goal: 'Goals', task: 'Tasks', idea: 'Investment ideas', place: 'Places', event: 'Events', application: 'Applications', item: 'Gear', project: 'Projects', book: 'Books', reading: 'Reading' };
	const ICONS: Record<Kind, string> = {
		action: 'M13 3.500 5.500 13.500H12l-1 7 7.500-10H12Z',
		page: 'M6 3.500h8l4 4v13H6ZM14 3.500v4h4',
		reading: 'M12 6Q7 3 2 5v14q5-2 10 1 5-3 10-1V5q-5-2-10 1v14',
		trip: 'M9 7V4.500h6V7M4 7h16v12.500H4ZM8.500 7v12.500M15.500 7v12.500',
		goal: 'M12 20 4.750 12.750a4.500 4.500 0 0 1 6.500-6.250L12 7.250l.750-.750a4.500 4.500 0 0 1 6.500 6.250Z',
		task: 'M4 5.500l1.500 1.500L8.500 4M4 12l1.500 1.500 3-3M4 18.500 5.500 20l3-3M12 6h8M12 12.500h8M12 19h8',
		idea: 'M9 18h6M10 21h4M12 3a6 6 0 0 0-3.500 10.900V15.500h7v-1.600A6 6 0 0 0 12 3Z',
		place: 'M12 21s-7-6.200-7-11.500a7 7 0 0 1 14 0C19 14.800 12 21 12 21ZM12 12a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5Z',
		event: 'M4 7.500h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4Z',
		application: 'M6 3.500h8.500L19 8v12.500H6ZM14 3.500V8.500h5M9.500 15l2 2 3.500-4',
		book: 'M5 4h4v16H5ZM9 4h4v16H9ZM14 5.200l3.800-1 3.700 15-3.800 1Z',
		item: 'M6.500 20V10a5.500 5.500 0 0 1 11 0v10ZM9.500 5V3.500h5V5M9.500 14h5v6h-5Z',
		project: 'M3.500 6.500h6l2 2.500h9V19h-17Z'
	};
	const DARK = '#dark';
	const LIGHT = '#light';
	/** An action with this end opens the form of its page. */
	const NEW = '#new';
	const action = (title: string, href: string, more = ''): Entry => ({ kind: 'action', title, detail: '', href, more });
	const ACTIONS = [
		action('New trip', '/trips#new', 'create add'),
		action('This week in the calendar', '/calendar?view=week', 'agenda events'),
		action('Use the dark appearance', DARK, 'theme night'),
		action('Use the light appearance', LIGHT, 'theme day')
	];

	const answers = new Answers<Entry[]>(1);
	let dialog: HTMLDialogElement;
	let input: HTMLInputElement;
	let entries = $state.raw<Entry[]>([]);
	let failed = $state(false);
	let text = $state('');
	let at = $state(0);
	/** Closed, the page does not carry the results. */
	let shown = $state(false);

	const pages = $derived(areas.map(({ href, label }): Entry => ({ kind: 'page', title: label, detail: '', href })));
	/** Without a result, the words can become a task. */
	const offer = $derived(action(`New task “${text.trim()}”`, `/tasks${NEW}`));
	const groups = $derived.by((): Found[] => {
		if (text.trim()) {
			const found = find([...ACTIONS, ...pages, ...entries], text);
			return found.length ? found : [{ kind: 'action', entries: [offer] }];
		}
		const trips = entries.filter(({ kind }) => kind === 'trip').slice(0, 3);
		return [
			...(trips.length ? [{ kind: 'trip' as const, entries: trips }] : []),
			{ kind: 'action', entries: [...entries.filter(({ kind }) => kind === 'action'), ...ACTIONS] },
			{ kind: 'page', entries: pages }
		];
	});
	const nothing = $derived(groups[0]?.entries[0] === offer);
	const list = $derived(groups.flatMap((group) => group.entries));
	const active = $derived(Math.min(at, list.length - 1));
	const status = $derived(text.trim() ? (nothing ? `Nothing matches “${text.trim()}”.` : counted(list.length, 'result')) : '');

	export function open() {
		if (dialog.open) return;
		text = '';
		at = 0;
		shown = true;
		dialog.showModal();
		input.focus();
		void load();
	}
	/** The copy shows at once, and the answer of the server replaces it. */
	async function load() {
		entries = answers.get(PATH)?.value ?? [];
		try {
			const response = await fetch(PATH, { cache: 'no-store', signal: AbortSignal.timeout(8000) });
			if (response.status === 403) entries = [];
			if (!response.ok) throw new Error();
			entries = ((await response.json()) as { entries: Entry[] }).entries;
			answers.set(PATH, entries);
			failed = false;
		} catch {
			failed = true;
		}
	}
	async function run(entry: Entry) {
		dialog.close();
		if (entry.href === DARK || entry.href === LIGHT) {
			const theme = entry.href === DARK ? 'dark' : 'light';
			if (currentTheme() !== theme) applyTheme(theme);
		} else if (!entry.href.startsWith('/') || entry.href.startsWith('/rooms/') || entry.href.startsWith('/explore')) {
			// A task of the vault opens in Obsidian. The renderer needs the room page's own security policy, also when Enter opens it.
			location.assign(entry.href);
		} else if (entry.href.endsWith(NEW)) await goto(entry.href.slice(0, -NEW.length), { state: { create: true, ...(entry === offer ? { name: text.trim() } : {}) } });
		else await goto(entry.href);
	}
	function click(event: MouseEvent, entry: Entry) {
		// Another tab or window is the choice of the browser.
		if (event.metaKey || event.ctrlKey || event.shiftKey || event.button) return;
		event.preventDefault();
		void run(entry);
	}
	async function choose(next: number) {
		at = (next + list.length) % Math.max(1, list.length);
		await tick();
		document.getElementById(`${uid}-${at}`)?.scrollIntoView({ block: 'nearest' });
	}
	function keydown(event: KeyboardEvent) {
		if (event.isComposing) return;
		const { key } = event;
		if (key === 'ArrowDown') void choose(active + 1);
		else if (key === 'ArrowUp') void choose(active - 1);
		else if (key === 'Enter' && list[active]) {
			if (event.metaKey || event.ctrlKey) document.getElementById(`${uid}-${active}`)?.dispatchEvent(new MouseEvent('click', { metaKey: event.metaKey, ctrlKey: event.ctrlKey, cancelable: true }));
			else void run(list[active]);
		} else return;
		event.preventDefault();
	}
	const onMac = () => /Mac|iPhone|iPad/.test(navigator.platform);
	function shortcut(event: KeyboardEvent) {
		// On the Mac, Control-K deletes to the end of the line in a field.
		if (event.key.toLowerCase() !== 'k' || !(onMac() ? event.metaKey : event.ctrlKey) || event.shiftKey || event.altKey) return;
		if (dialog.open) dialog.close();
		// A form keeps what is typed in it. The search would lead away from it.
		else if (document.querySelector('dialog[open]')) return;
		else open();
		event.preventDefault();
	}
	/** The dialog fills its box, so a click on the dialog itself is beside the box. */
	const beside = (event: MouseEvent) => event.target === dialog && dialog.close();
</script>

<svelte:window onkeydown={shortcut} />

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions (Escape and the button close it too) -->
<dialog bind:this={dialog} aria-label="Search" onclick={beside} onclose={() => (shown = dialog.open)}>
	<div class="box glass">
		<div class="field">
			<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M10.500 17a6.500 6.500 0 1 0 0-13 6.500 6.500 0 0 0 0 13ZM15.500 15.500 20 20" /></svg>
			<input
				bind:this={input}
				bind:value={text}
				oninput={() => (at = 0)}
				onkeydown={keydown}
				type="text"
				role="combobox"
				aria-label="Search pages, trips, goals, tasks, gear, places and projects"
				aria-expanded="true"
				aria-autocomplete="list"
				aria-controls="{uid}-list"
				aria-activedescendant={list.length ? `${uid}-${active}` : undefined}
				placeholder="Search or do something"
				autocomplete="off"
				autocapitalize="none"
				autocorrect="off"
				spellcheck="false"
				enterkeyhint="go"
			/>
			<button type="button" class="button quiet" onclick={() => dialog.close()}>Close</button>
		</div>
		<div class="results" id="{uid}-list" role="listbox" aria-label="Results">
			{#each shown ? groups : [] as group, g (group.kind)}
				{const before = $derived(groups.slice(0, g).reduce((sum, other) => sum + other.entries.length, 0))}
				<div role="group" aria-labelledby="{uid}-{group.kind}">
					<p id="{uid}-{group.kind}" class="kind">{HEADINGS[group.kind]}</p>
					{#each group.entries as entry, i (entry.href)}
						<a
							id="{uid}-{before + i}"
							role="option"
							class={{ action: entry.kind === 'action' }}
							tabindex="-1"
							aria-selected={before + i === active}
							aria-current={entry.href === page.url.pathname ? 'page' : undefined}
							href={entry.href}
							onclick={(event) => click(event, entry)}
							onpointermove={() => (at = before + i)}
						>
							<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={ICONS[entry.kind]} /></svg>
							<span class="title">{entry.title}</span>
							{#if entry.detail}<span class="detail">{entry.detail}</span>{/if}
						</a>
					{/each}
				</div>
			{/each}
		</div>
		<p class={['status', 'small', 'muted', { 'visually-hidden': !nothing }]} role="status">{status}</p>
		{#if failed}<p class="status small muted">The names did not load. Pages and actions still work.</p>{/if}
	</div>
</dialog>

<style>
	dialog {
		position: fixed;
		inset: 0;
		width: 100%;
		max-width: none;
		height: 100dvh;
		max-height: none;
		margin: 0;
		padding: 0;
		border: 0;
		background: none;
		color: var(--text);
		overflow: hidden;
	}
	dialog::backdrop {
		background: rgb(4 22 24 / 0.3);
	}
	.box {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		grid-template-rows: auto minmax(0, 1fr) auto;
		height: 100%;
		padding-top: env(safe-area-inset-top);
		background: var(--surface);
	}
	.field {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		padding: 0.5rem 0.5rem 0.5rem 1rem;
		border-bottom: 1px solid var(--line);
	}
	.field .icon {
		color: var(--muted);
	}
	/* The whole dialog belongs to this field, and the line of the active result shows where the keyboard is. */
	input {
		flex: 1;
		min-width: 0;
		min-height: 2.75rem;
		padding: 0;
		border: 0;
		outline: none;
		background: none;
		font-size: 1.1875rem;
	}
	input::placeholder {
		color: var(--muted);
		opacity: 1;
	}
	.results {
		padding: 0.5rem 0.5rem calc(1rem + env(safe-area-inset-bottom));
		overflow-y: auto;
		overscroll-behavior: contain;
	}
	.kind {
		padding: 0.75rem 0.625rem 0.25rem;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 600;
	}
	a {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: 2.75rem;
		padding: 0.25rem 0.625rem;
		border-radius: var(--radius-small);
		color: var(--text);
		text-decoration: none;
		scroll-margin-block: 2.5rem;
	}
	a .icon {
		flex: none;
		color: var(--muted);
	}
	.title {
		overflow: hidden;
		font-weight: 540;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.detail {
		flex: 0 1 auto;
		min-width: 3rem;
		margin-left: auto;
		overflow: hidden;
		color: var(--muted);
		font-size: 0.875rem;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	a[aria-selected='true'] {
		background: var(--accent);
		color: var(--on-accent);
	}
	a[aria-selected='true'] :is(.icon, .detail) {
		color: inherit;
	}
	.status {
		padding: 0.75rem 1rem;
	}

	@media (width < 40rem) {
		a.action {
			display: grid;
			grid-template-columns: auto minmax(0, 1fr);
			row-gap: 0;
		}
		.action .title {
			white-space: normal;
		}
		.action .detail {
			grid-column: 2;
			margin-left: 0;
		}
	}
	@media (width >= 40rem) {
		.box {
			width: min(40rem, 100vw - 2rem);
			height: auto;
			max-height: min(34rem, 76dvh);
			margin: 12dvh auto 0;
			padding-top: 0;
			border-radius: 1.25rem;
			background: var(--glass-strong);
			box-shadow: var(--shadow);
			overflow: hidden;
		}
		a {
			min-height: 2.375rem;
		}
		dialog[open] .box {
			animation: arrive 200ms cubic-bezier(0.2, 0, 0, 1);
		}
	}
	@media (width >= 40rem) and ((prefers-reduced-transparency: reduce) or (prefers-contrast: more)) {
		.box {
			background: var(--surface);
		}
	}
	@keyframes arrive {
		from {
			opacity: 0;
			translate: 0 -0.5rem;
			scale: 0.985;
		}
	}
</style>
