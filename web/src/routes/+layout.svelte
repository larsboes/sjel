<script lang="ts">
	import '../app.css';
	import { onMount } from 'svelte';
	import { afterNavigate, beforeNavigate, onNavigate, refreshAll } from '$app/navigation';
	import { navigating, page, updated } from '$app/state';
	import { arrived, connection, leave, noteAnswer } from '#lib/memory/browser.svelte.js';
	import { formatClock, ZONE } from '#lib/overview-time.js';
	import { groupsWith, SETTINGS } from '#lib/search/areas.js';
	import Search from '#lib/search/Search.svelte';
	import { localTime } from '#lib/trips/time.js';
	import { skyAt } from '#lib/ui/sky.js';
	import { Typed } from '#lib/ui/typed.js';
	import ThemeButton from '#lib/ui/ThemeButton.svelte';
	import MoreSheet from './MoreSheet.svelte';

	let { children, data } = $props();

	const groups = $derived(groupsWith(data.trains));
	const areas = $derived([...groups.flatMap((group) => group.areas), SETTINGS]);
	let more = $state(false);
	let search = $state<Search>();
	const skyNow = () => skyAt(localTime(Date.now(), ZONE).time);
	let sky = $state(skyNow());
	$effect(() => {
		const timer = setInterval(() => (sky = skyNow()), 5 * 60_000);
		return () => clearInterval(timer);
	});
	const isIn = (href: string) =>
		page.url.pathname === href || (href !== '/' && page.url.pathname.startsWith(`${href}/`));

	// A visited page shows its last content at once, and then loads again: lib/memory/pages.ts.
	beforeNavigate(({ from, to, willUnload }) => {
		// After a release, the next page comes from the new version.
		if (updated.current && !willUnload && to?.url) return void (location.href = to.url.href);
		if (from && !willUnload && from.url.pathname !== to?.url.pathname) leave(from.url);
	});
	afterNavigate(({ to }) => {
		typed.clear();
		if (to) void arrived(new URL(to.url), refreshAll).catch(() => noteAnswer(false));
	});

	// A change of the address inside a page, such as a filter, does not fade. Safari animates a swipe back by itself.
	onNavigate((navigation) => {
		if (navigation.type === 'popstate') return;
		if (!document.startViewTransition || navigation.from?.url.pathname === navigation.to?.url.pathname) return;
		if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
		return new Promise((resolve) => {
			document.startViewTransition(async () => {
				resolve();
				await navigation.complete;
			});
		});
	});

	// The phone keeps the page open for days. It loads the data again when the owner comes back to it.
	const RELOAD_AFTER = 60_000;
	/** The apps keep a page while another screen of theirs shows, and the owner can change the same record there. */
	const old = () => Date.now() - hiddenAt > (data.screen ? 0 : RELOAD_AFTER);
	let hiddenAt = 0;
	async function visibilityChanged() {
		sky = skyNow();
		if (document.hidden) hiddenAt = Date.now();
		else await resume();
	}
	const typed = new Typed();
	/** Runs the version and reachability checks in parallel when returning to the page. */
	async function resume(): Promise<void> {
		const checkOld = old();
		const [isNew, reached] = await Promise.all([
			updated.check().catch(() => false),
			checkOld ? fetch('/healthz', { cache: 'no-store', signal: AbortSignal.timeout(8000) }).then((r) => r.ok, () => false) : Promise.resolve(false)
		]);
		if (isNew && !typed.any && !document.querySelector('dialog[open]')) {
			location.reload();
			return;
		}
		if (!checkOld) return;
		noteAnswer(reached);
		if (reached) await refreshAll();
	}
	/** Loads the new version after a release, when the owner comes back. Never over input: then the next page does it. */
	async function renew(): Promise<boolean> {
		const isNew = await updated.check().catch(() => false);
		if (!isNew || typed.any || document.querySelector('dialog[open]')) return false;
		location.reload();
		return true;
	}
	/** Without the server the page stays as it is, also with a form that is half filled in. */
	async function reload() {
		const reached = await fetch('/healthz', { cache: 'no-store', signal: AbortSignal.timeout(8000) }).then((r) => r.ok, () => false);
		noteAnswer(reached);
		if (reached) await refreshAll();
	}
	/** A page that the browser kept whole for Back can be old, and the login can have ended. */
	const shownAgain = (event: PageTransitionEvent) => event.persisted && void reload();

	onMount(() => {
		// Defer service worker registration past first paint so precaching never competes with initial draw.
		const register = () => {
			if (!('serviceWorker' in navigator)) return;
			void navigator.serviceWorker.register('/service-worker.js', { type: 'module' }).catch(() => {});
		};
		const idle = 'requestIdleCallback' in window
			? window.requestIdleCallback(register, { timeout: 2000 })
			: undefined;
		const fallback = idle === undefined ? setTimeout(register, 1500) : undefined;

		let source: EventSource | undefined;
		let refreshTimer: ReturnType<typeof setTimeout> | undefined;
		const connect = () => {
			if (document.hidden || source) return;
			let opened = false;
			source = new EventSource('/api/events');
			const changed = () => {
				clearTimeout(refreshTimer);
				// The owner can start to type while this waits. New data would put the old text back.
				refreshTimer = setTimeout(() => {
					if (!typed.any && !document.querySelector('dialog[open]')) void refreshAll();
				}, 250);
			};
			source.onmessage = changed;
			// The browser tries again by itself, so this is the first sign of a connection.
			source.onopen = () => {
				if (connection.lostAt && !typed.any) void reload();
				// The server keeps no list of what it sent while the connection was gone.
				else if (opened) changed();
				opened = true;
			};
			source.onerror = () => {
				// Let the browser stop retrying after lost access; visibility/focus checks recover on return.
				if (source?.readyState === EventSource.CLOSED) source = undefined;
			};
		};
		const disconnect = () => {
			clearTimeout(refreshTimer);
			source?.close();
			source = undefined;
		};
		const onVis = () => (document.hidden ? disconnect() : connect());
		document.addEventListener('visibilitychange', onVis);
		connect();

		return () => {
			if (idle !== undefined && 'cancelIdleCallback' in window) window.cancelIdleCallback(idle);
			if (fallback !== undefined) clearTimeout(fallback);
			document.removeEventListener('visibilitychange', onVis);
			disconnect();
		};
	});
</script>

<svelte:document onvisibilitychange={visibilityChanged} oninputcapture={({ target }) => typed.note(target)} onchangecapture={({ target }) => typed.note(target)} />
<svelte:window onpageshow={shownAgain} onfocus={renew} />

{#if !data.screen}<div class="sky" data-time={sky} aria-hidden="true"></div>{/if}
<a class="skip" href="#content">Skip to the content</a>
{#if navigating.to}<div class="progress" aria-hidden="true"></div>{/if}

{#snippet symbol(path: string)}<svg viewBox="0 0 24 24" aria-hidden="true"><path d={path} /></svg>{/snippet}
{#snippet loupe()}{@render symbol('M10.500 17a6.500 6.500 0 1 0 0-13 6.500 6.500 0 0 0 0 13ZM15.500 15.500 20 20')}{/snippet}

<div class={{ shell: true, screen: data.screen }}>
	{#if !data.screen}
		<header>
			<a class="brand" href="/">Sjel</a>
			<button type="button" class="find glass" aria-haspopup="dialog" aria-keyshortcuts="Meta+K Control+K" onclick={() => search?.open()}>
				{@render loupe()}<span>Search</span><kbd aria-hidden="true">⌘K</kbd>
			</button>
			<nav class="glass" aria-label="Areas">
				{#each groups as group (group.title)}
					<p class="group" aria-hidden="true">{group.title}</p>
					<ul>
						{#each group.areas as { href, label, icon, phone } (href)}
							<li class={{ wide: !phone }}>
								<a {href} data-sveltekit-reload={href === '/explore'} aria-current={isIn(href) ? 'page' : undefined}>{@render symbol(icon)}{label}</a>
							</li>
						{/each}
					</ul>
				{/each}
				<button type="button" aria-haspopup="dialog" class={['more', { here: areas.some(({ href, phone }) => !phone && isIn(href)) }]} onclick={() => (more = true)}>
					{@render symbol('M4.500 7h15M4.500 12h15M4.500 17h15')}
					More
				</button>
			</nav>
			<div class="foot">
				<a href={SETTINGS.href} aria-current={isIn(SETTINGS.href) ? 'page' : undefined}>{@render symbol(SETTINGS.icon)}{SETTINGS.label}</a>
				<ThemeButton />
			</div>
		</header>
	{/if}
	<main id="content" tabindex="-1">
		{#if connection.lostAt}
			<p class="lost small" role="status">No connection. This page is from {formatClock(connection.lostAt)}.</p>
		{/if}
		{@render children()}
	</main>
</div>

{#if !data.screen}<Search bind:this={search} {areas} />{/if}
{#if more}<MoreSheet {groups} {isIn} onclose={() => (more = false)} />{/if}

<style>
	.skip {
		position: fixed;
		z-index: 3;
		top: 0.5rem;
		left: 0.5rem;
		padding: 0.5rem 1rem;
		border-radius: 0.5rem;
		background: var(--accent);
		color: var(--on-accent);
	}
	.skip:not(:focus) {
		transform: translateY(-200%);
	}
	/* Only a slow load shows it. */
	.progress {
		position: fixed;
		z-index: 2;
		inset: 0 0 auto;
		height: 2px;
		background: var(--accent);
		transform-origin: left;
		animation: progress 4s 250ms ease-out both;
	}
	@keyframes progress {
		from {
			transform: scaleX(0);
		}
		to {
			transform: scaleX(0.9);
		}
	}

	.brand {
		color: var(--text);
		font-stretch: 118%;
		font-weight: 740;
		letter-spacing: -0.03em;
		line-height: 2.25rem;
		text-decoration: none;
	}
	.find,
	.more {
		border: 0;
		background: none;
		cursor: pointer;
	}
	nav :is(a, button),
	.foot a {
		display: flex;
		align-items: center;
		color: var(--muted);
		font-weight: 520;
		text-decoration: none;
	}
	nav :is(a, button):hover,
	.foot a:hover {
		color: var(--text);
	}
	nav :is(a[aria-current], .here) {
		color: var(--accent);
	}
	svg {
		flex: none;
		width: 1.375rem;
		height: 1.375rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.75;
		stroke-linecap: round;
		stroke-linejoin: round;
	}
	main {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 1.75rem;
		min-width: 0;
		padding: calc(env(safe-area-inset-top) + 1.25rem) var(--gutter) calc(var(--bar) + 2rem);
	}
	main:focus {
		outline: none;
	}
	/* One page inside the Swift apps: their bar floats over the page, and their title bar stands above it. */
	:global(:root:has(.shell.screen)) {
		--bar: env(safe-area-inset-bottom);
	}
	/* The background of the app shows through. */
	:global(body:has(> * > .shell.screen, > .shell.screen)) {
		background: none;
	}
	.screen main {
		padding-bottom: calc(var(--bar) + 1.5rem);
	}
	.lost {
		width: fit-content;
		padding: 0.375rem 0.875rem;
		border-radius: 2rem;
		background: var(--warn-soft);
		color: var(--warn);
		font-weight: 550;
	}

	@media (width < 56rem) {
		:global(:root) {
			--dock: max(0.75rem, env(safe-area-inset-bottom));
			--dock-height: min(3.625rem, 18vw);
			--bar: calc(var(--dock-height) + var(--dock));
		}
		/* The bar of the areas and the round button of the search float over the page, in reach of the thumb. */
		nav,
		.find {
			position: fixed;
			z-index: 4;
			bottom: var(--dock);
			height: var(--dock-height);
			border-radius: 2rem;
			background: var(--glass);
			box-shadow: var(--shadow);
		}
		nav {
			left: max(0.75rem, env(safe-area-inset-left));
			right: calc(max(0.75rem, env(safe-area-inset-right)) + min(4.125rem, 20vw));
			display: grid;
			grid-auto-flow: column;
			/* Give longer names their own space when large type leaves less room beside Search. */
			container-type: inline-size;
			grid-auto-columns: minmax(max-content, 1fr);
			padding: 0.1875rem;
		}
		.find {
			right: max(0.75rem, env(safe-area-inset-right));
			display: grid;
			place-items: center;
			width: var(--dock-height);
			padding: 0;
			color: var(--text);
			transition: scale var(--spring);
		}
		.find:active {
			scale: 0.92;
		}
		.find span {
			position: absolute;
			overflow: hidden;
			width: 1px;
			height: 1px;
			clip-path: inset(50%);
		}
		nav ul,
		nav li {
			display: contents;
		}
		/* The bar names the places, so the title of the page stands alone. */
		.brand,
		kbd,
		.group,
		nav .wide,
		.foot {
			display: none;
		}
		nav :is(a, button) {
			flex-direction: column;
			justify-content: center;
			gap: 0.0625rem;
			min-width: 0;
			padding: 0 0.2em;
			border-radius: 2rem;
			font-size: min(0.6875rem, 5.5cqi);
			font-weight: 580;
			letter-spacing: -0.005em;
			transition: background-color var(--quick);
		}
		nav svg {
			width: min(1.375rem, 12cqi);
			height: min(1.375rem, 12cqi);
		}
		nav :is(a[aria-current], .here) {
			background: var(--glass-chosen);
			box-shadow: var(--shine);
		}
		nav :is(a, button):focus-visible {
			outline-offset: -3px;
		}
	}

	@media (width >= 56rem) {
		.glass {
			-webkit-backdrop-filter: none;
			backdrop-filter: none;
		}
		.more {
			display: none;
		}
		.shell:not(.screen) {
			display: grid;
			grid-template-columns: 15rem minmax(0, 1fr);
			min-height: 100dvh;
		}
		/* It floats beside the page. Nothing scrolls below it, so it needs no blur. */
		header {
			position: sticky;
			top: 0.75rem;
			display: flex;
			flex-direction: column;
			align-items: stretch;
			height: calc(100dvh - 1.5rem);
			margin: 0.75rem 0 0.75rem 0.75rem;
			padding: 1.125rem 0.625rem 0.625rem;
			border-radius: 1.75rem;
			background: var(--card);
			box-shadow: var(--shadow);
			overflow-y: auto;
			scrollbar-width: none;
		}
		.brand {
			padding-left: 0.625rem;
			font-size: 1.25rem;
		}
		.find {
			display: flex;
			flex: none;
			align-items: center;
			gap: 0.625rem;
			height: 2.25rem;
			margin-top: 0.625rem;
			padding: 0 0.625rem;
			border-radius: 1.25rem;
			background: var(--control);
			color: var(--muted);
			font-size: 0.9375rem;
		}
		.find:hover {
			color: var(--text);
		}
		kbd {
			margin-left: auto;
			font: inherit;
			font-size: 0.8125rem;
		}
		.group {
			margin: 1rem 0 0.25rem;
			padding-left: 0.625rem;
			color: var(--muted);
			font-size: 0.75rem;
			font-weight: 600;
		}
		nav ul {
			display: grid;
			gap: 0.0625rem;
		}
		nav a,
		.foot a {
			gap: 0.625rem;
			min-height: 2rem;
			padding: 0 0.625rem;
			border-radius: 1rem;
			font-size: 0.9375rem;
			transition: background-color var(--quick);
		}
		header svg {
			width: 1.25rem;
			height: 1.25rem;
		}
		nav a:hover,
		.foot a:hover {
			background: var(--fill);
		}
		nav a[aria-current],
		.foot a[aria-current] {
			background: light-dark(rgb(11 110 117 / 0.13), rgb(111 214 216 / 0.16));
			color: var(--accent);
			font-weight: 620;
		}
		.foot {
			display: grid;
			gap: 0.0625rem;
			margin-top: auto;
			padding-top: 1rem;
		}
		main {
			width: 100%;
			max-width: 68rem;
			padding: 2.5rem var(--gutter) 5rem;
		}
		/* A page with several areas uses the whole width. */
		main:has(> :global([data-wide], [data-full])) {
			max-width: 88rem;
		}
	}
</style>
