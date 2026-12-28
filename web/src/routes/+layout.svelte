<script lang="ts">
	import '../app.css';
	import { afterNavigate, beforeNavigate, onNavigate, refreshAll } from '$app/navigation';
	import { navigating, page } from '$app/state';
	import { arrived, connection, leave, noteAnswer } from '#lib/memory/browser.svelte.js';
	import { formatClock } from '#lib/overview-time.js';
	import { groupsWith, SETTINGS } from '#lib/search/areas.js';
	import Search from '#lib/search/Search.svelte';
	import ThemeButton from '#lib/ui/ThemeButton.svelte';
	import MoreSheet from './MoreSheet.svelte';

	let { children, data } = $props();

	const groups = $derived(groupsWith(data.trains));
	const areas = $derived([...groups.flatMap((group) => group.areas), SETTINGS]);
	let more = $state(false);
	let search: Search;
	const isIn = (href: string) =>
		page.url.pathname === href || (href !== '/' && page.url.pathname.startsWith(`${href}/`));

	// A visited page shows its last content at once, and then loads again: lib/memory/pages.ts.
	beforeNavigate(({ from, to, willUnload }) => {
		if (from && !willUnload && from.url.pathname !== to?.url.pathname) leave(from.url);
	});
	afterNavigate(({ to }) => {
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
	let hiddenAt = 0;
	function visibilityChanged() {
		if (document.hidden) hiddenAt = Date.now();
		else if (Date.now() - hiddenAt > RELOAD_AFTER) void reload();
	}
	/** Without the server the page stays as it is, also with a form that is half filled in. */
	async function reload() {
		const reached = await fetch('/healthz', { cache: 'no-store', signal: AbortSignal.timeout(8000) }).then((r) => r.ok, () => false);
		noteAnswer(reached);
		if (reached) await refreshAll();
	}
	/** A page that the browser kept whole for Back can be old, and the login can have ended. */
	const shownAgain = (event: PageTransitionEvent) => event.persisted && void reload();
</script>

<svelte:document onvisibilitychange={visibilityChanged} />
<svelte:window onpageshow={shownAgain} />

<a class="skip" href="#content">Skip to the content</a>
{#if navigating.to}<div class="progress" aria-hidden="true"></div>{/if}

{#snippet symbol(path: string)}<svg viewBox="0 0 24 24" aria-hidden="true"><path d={path} /></svg>{/snippet}
{#snippet loupe()}{@render symbol('M10.500 17a6.500 6.500 0 1 0 0-13 6.500 6.500 0 0 0 0 13ZM15.500 15.500 20 20')}{/snippet}

<div class="shell">
	<header>
		<a class="brand" href="/">Sjel</a>
		<button type="button" class="find glass" aria-haspopup="dialog" aria-keyshortcuts="Meta+K Control+K" onclick={() => search.open()}>
			{@render loupe()}<span>Search</span><kbd aria-hidden="true">⌘K</kbd>
		</button>
		<nav class="glass" aria-label="Areas">
			{#each groups as group (group.title)}
				<p class="group" aria-hidden="true">{group.title}</p>
				<ul>
					{#each group.areas as { href, label, icon, phone } (href)}
						<li class={{ wide: !phone }}>
							<a {href} aria-current={isIn(href) ? 'page' : undefined}>{@render symbol(icon)}{label}</a>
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
	<main id="content" tabindex="-1">
		{#if connection.lostAt}
			<p class="lost small" role="status">No connection. This page is from {formatClock(connection.lostAt)}.</p>
		{/if}
		{@render children()}
	</main>
</div>

<Search bind:this={search} {areas} />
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

	header {
		display: flex;
		align-items: center;
		padding: calc(env(safe-area-inset-top) + 0.25rem) var(--gutter) 0;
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
		padding: 0.75rem var(--gutter) calc(var(--bar) + 2rem);
	}
	main:focus {
		outline: none;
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
			--bar: calc(3.625rem + var(--dock));
		}
		/* The bar of the areas and the round button of the search float over the page, in reach of the thumb. */
		nav,
		.find {
			position: fixed;
			z-index: 4;
			bottom: var(--dock);
			height: 3.625rem;
			border-radius: 2rem;
			background: var(--glass);
			box-shadow: var(--shadow);
		}
		nav {
			left: max(0.75rem, env(safe-area-inset-left));
			right: calc(max(0.75rem, env(safe-area-inset-right)) + 4.125rem);
			display: grid;
			grid-auto-flow: column;
			grid-auto-columns: minmax(0, 1fr);
			padding: 0.1875rem;
		}
		.find {
			right: max(0.75rem, env(safe-area-inset-right));
			display: grid;
			place-items: center;
			width: 3.625rem;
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
		/* A planning page has its own bar with the way back, so the plan starts higher. */
		.shell:has(:global([data-wide])) .brand,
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
			padding: 0;
			border-radius: 2rem;
			font-size: 0.6875rem;
			font-weight: 580;
			letter-spacing: -0.005em;
			transition: background-color var(--quick);
		}
		nav :is(a[aria-current], .here) {
			background: light-dark(rgb(11 110 117 / 0.11), rgb(111 214 216 / 0.15));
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
		.shell {
			display: grid;
			grid-template-columns: 14rem minmax(0, 1fr);
			min-height: 100dvh;
		}
		header {
			position: sticky;
			top: 0;
			flex-direction: column;
			align-items: stretch;
			height: 100dvh;
			padding: 1.25rem 0.75rem 0.75rem;
			border-right: 1px solid var(--line);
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
			border-radius: var(--radius-small);
			background: var(--surface);
			box-shadow: var(--raise);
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
			margin: 1.125rem 0 0.25rem;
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
			min-height: 2.125rem;
			padding: 0 0.625rem;
			border-radius: var(--radius-small);
			font-size: 0.9375rem;
			transition: background-color var(--quick);
		}
		header svg {
			width: 1.25rem;
			height: 1.25rem;
		}
		nav a:hover,
		.foot a:hover {
			background: light-dark(rgb(9 52 56 / 0.05), rgb(214 240 241 / 0.06));
		}
		nav a[aria-current],
		.foot a[aria-current] {
			background: var(--accent-soft);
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
			max-width: 64rem;
			padding: 2rem var(--gutter) 5rem;
		}
		/* A page with several areas uses the whole width. */
		main:has(> :global([data-wide], [data-full])) {
			max-width: 100rem;
		}
	}

	/* In the Swift apps, which bring their own menu: README, "Pages in the apps". */
	:global(html[data-app]) {
		--dock: env(safe-area-inset-bottom);
		--bar: env(safe-area-inset-bottom);
	}
	:global(html[data-app]) header {
		display: none;
	}
	:global(html[data-app]) .shell {
		display: block;
	}
</style>
