<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { statesOf, type Live } from '#lib/atlas/live.js';
	import { AtlasIndex } from '#lib/atlas/model.js';
	import { connection } from '#lib/memory/browser.svelte.js';
	import { count, href, machineColumns, offSentence, readPlace, up, view } from '#lib/atlas/view.js';
	import AtlasList from './AtlasList.svelte';
	import Few from './Few.svelte';
	import Ground from './Ground.svelte';
	import Panel from './Panel.svelte';
	import Story from './Story.svelte';

	let { data } = $props();

	const place = $derived(readPlace((page.shallow?.url ?? page.url).searchParams));
	const index = $derived(new AtlasIndex(data.atlas));
	const shown = $derived(view(index, place));
	const back = $derived(up(place, index));

	const title = $derived(shown.story?.flow.title ?? (shown.off ? `${shown.off.entity.name} is off` : shown.at?.name));
	const summary = $derived.by(() => {
		const n = (kind: string) => index.atlas.entities.filter((e) => e.kind === kind).length;
		const machines = machineColumns(index).machines.length;
		return `${count(n('area'), 'area')}, ${count(n('project'), 'project')} and the ${count(machines, 'machine')} they run on. Pick anything.`;
	});

	// --- How things are now ------------------------------------------------------------------------------
	const EVERY = 15_000;
	const KEY = 'sjel-atlas-now';
	let now = $state(true);
	let answer = $state.raw<Live | null>(null);
	let lost = $state(false);
	/** The page load and the repeated question can each be the newer one. */
	const measured = $derived(data.live && answer ? (answer.at > data.live.at ? answer : data.live) : data.live);
	const live = $derived(now ? measured : null);
	const states = $derived(statesOf(index, live));
	async function ask() {
		if (document.hidden || !now || !measured) return;
		try {
			const response = await fetch('/api/atlas/live', { cache: 'no-store', signal: AbortSignal.timeout(8000) });
			if (!response.ok) throw new Error(String(response.status));
			answer = await response.json();
			lost = false;
		} catch {
			lost = true;
		}
	}
	function toggle() {
		now = !now;
		try {
			localStorage.setItem(KEY, now ? '1' : '0');
		} catch {
			// The choice then lasts until the page closes.
		}
		void ask();
	}
	onMount(() => {
		try {
			now = localStorage.getItem(KEY) !== '0';
		} catch {
			// Shows the state.
		}
		const timer = setInterval(ask, EVERY);
		document.addEventListener('visibilitychange', ask);
		return () => {
			clearInterval(timer);
			document.removeEventListener('visibilitychange', ask);
		};
	});

	let main = $state<HTMLElement>();
	let list = $state<ReturnType<typeof AtlasList>>();

	/** Goes to an address of this page without loading anything. Focus follows, so that a screen reader reads the answer. */
	async function open(to: string) {
		const left = shown.strong;
		const upward = back !== null && to === href(back);
		const step = Boolean(shown.story) && to.includes('?story=');
		await goto(to, { shallow: true, replace: step });
		await tick();
		const thing = upward && left ? main?.querySelector<HTMLElement>(`.ground [data-id="${CSS.escape(left.id)}"]`) : null;
		const target = thing?.checkVisibility() ? thing : main?.querySelector<HTMLElement>('.board h2[tabindex]');
		target?.focus({ preventScroll: true });
		// Nothing moves when it is already on the screen.
		target?.scrollIntoView({ block: 'nearest' });
	}

	/** Every link on this page is a real address. A plain click changes the view in place. */
	function follow(event: MouseEvent) {
		if (event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
		const link = (event.target as Element).closest('a');
		if (!link || link.origin !== location.origin || link.pathname !== page.url.pathname || link.hash) return;
		event.preventDefault();
		void open(link.pathname + link.search);
	}

	function key(event: KeyboardEvent) {
		if (event.metaKey || event.ctrlKey || event.altKey || document.querySelector('dialog[open]')) return;
		if ((event.target as Element).closest?.('input, textarea, select, [contenteditable]')) return;
		if (event.key === 'Escape' && back) {
			event.preventDefault();
			void open(href(back));
		} else if (event.key === '/') {
			event.preventDefault();
			list?.open();
		}
	}
</script>

<svelte:window onkeydown={key} />

<svelte:head><title>{title ? `${title} · ` : ''}Atlas · Sjel</title></svelte:head>

<!-- The handler only speeds up real links, which the keyboard already reaches. There is nothing to load before a click. -->
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="atlas" data-wide bind:this={main} onclick={follow} data-sveltekit-preload-data="false">
	<header>
		<h1>Atlas</h1>
		<p class="muted">{#if data.state === 'ok'}{summary}{' '}{/if}<a href="/atlas/data">See the data behind it</a> · <a data-sveltekit-reload href="/explore?scope=all">Explore all layers</a></p>
		{#if data.state !== 'ok'}
			<p class="notice">{data.state === 'missing' ? 'The Mac has not sent the atlas yet.' : 'This app cannot read the atlas from the Mac.'}</p>
		{/if}
		{#if measured}<label class="chip"><input type="checkbox" checked={now} onchange={toggle} />Show how it is now</label>{/if}
		{#if data.state === 'ok'}<a class="skip" href="#atlas-map">Skip to the map</a>{/if}
	</header>

	{#if data.state === 'ok'}
	<div class={['board', { rest: shown.mode === 'rest' }]}>
		<Panel {index} {place} {shown} {live} {states} lost={lost || connection.lostAt !== null} />
		<Ground {index} {place} {shown} {states} />
		{#if shown.mode === 'rest' && index.atlas.flows.length}
			<section class="stories" aria-labelledby="stories">
				<h2 id="stories" tabindex="-1">Follow one through</h2>
				<Few items={index.atlas.flows} first={12}>{#snippet row(flow)}<Story href={href({ story: flow.id })} title={flow.title} text={flow.question} />{/snippet}</Few>
			</section>
		{/if}
	</div>

	{#if shown.strong && back}
		<nav class="bar glass" aria-label="One level up">
			{#if shown.story}
				{const { flow, step } = $derived(shown.story)}
				<a href={href({})}>Close</a>
				<span>{step} of {flow.steps.length}</span>
				{#if step < flow.steps.length}<a href={href({ story: flow.id, step: step + 1 })}>Next</a>{:else}<a href={href({})}>Done</a>{/if}
			{:else if shown.off && !shown.at}
				<span>{offSentence(shown.off.entity, shown.off.impact)}</span>
				<a href={href(back)}>Turn on</a>
			{:else}
				<a href={href(back)}>‹ {back.off ? 'What if' : (index.get(back.at)?.name ?? 'Everything')}</a>
			{/if}
		</nav>
	{/if}

	<AtlasList {index} bind:this={list} />
	{/if}
</div>

<style>
	/* The app shows this page without the menu of the web app, so its own width decides, not the one of the window. */
	.atlas {
		container: atlas / inline-size;
		/* The space for the names of the layers. */
		--label: 7rem;
		--attention: var(--warn);
		--alarm: var(--danger);
		/* Outline of a picked thing, and a form that is not picked. */
		--outline: var(--control-line);
		--form: color-mix(in oklab, var(--accent) 45%, var(--surface));
		--radius-pill: 2rem;
	}

	/* One colour for each state, for the map and the panel. The form says the same. */
	.atlas :global(.state-failed) {
		--state: var(--danger);
	}
	.atlas :global(.state-old) {
		--state: var(--warn);
	}
	.atlas :global(:is(.state-running, .state-ok)) {
		--state: var(--accent);
	}
	.atlas :global(:is(.state-unknown, .state-off)) {
		--state: var(--muted);
	}
	.atlas :global(.ground [class*='state-'] svg) {
		color: var(--state);
	}

	header {
		margin-bottom: 1.5rem;
	}

	.chip {
		margin-top: 0.75rem;
	}

	.skip {
		position: absolute;
		padding: 0.4rem 0.9rem;
		border-radius: var(--radius-pill);
		background: var(--accent);
		color: var(--on-accent);
		font-size: 0.875rem;
	}

	.skip:not(:focus) {
		clip-path: inset(50%);
		width: 1px;
		height: 1px;
		overflow: hidden;
	}

	.board {
		display: grid;
		gap: 1.5rem;
	}

	.board :global(.ground) {
		scroll-margin-top: 1rem;
	}

	/* Room for the trail above the heading of the panel. */
	.board :global(:is(h2[tabindex], [data-id])) {
		scroll-margin-block: 5rem;
	}

	.stories h2 {
		margin: 0 0 0.25rem;
		font-size: 1.25rem;
		line-height: 1.2;
		outline: none;
	}

	.stories h2:focus-visible {
		outline: 2px solid var(--accent);
		outline-offset: 4px;
		border-radius: 2px;
	}

	.stories :global(ul) {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(100%, 17rem), 1fr));
		column-gap: 1.5rem;
	}

	.bar {
		display: none;
	}

	@container atlas (width >= 55rem) {
		.board {
			grid-template: auto 1fr / minmax(0, 1fr) 18rem;
			row-gap: 0;
		}

		/* The panel comes first in the document, because it holds the answer. */
		.board :global(.answer) {
			grid-area: 1 / 2 / span 2;
		}

		.board.rest :global(.answer) {
			grid-row: 1;
			margin-bottom: 1.75rem;
		}

		.board :global(.ground) {
			grid-area: 1 / 1 / span 2;
		}

		.stories {
			grid-area: 2 / 2;
		}
	}

	@container atlas (width >= 75rem) {
		.board {
			grid-template-columns: minmax(0, 1fr) 19rem;
		}

		/* In line with the first column of the map. */
		header {
			padding-inline-start: var(--label);
		}
	}

	/* The shorter side stays in view while the longer one scrolls. */
	@media (height >= 700px) {
		@container atlas (width >= 55rem) {
			.board:not(.rest) > :global(*),
			.board > :global(.ground) {
				position: sticky;
				top: 1rem;
				align-self: start;
			}
		}
	}

	@container atlas (width < 55rem) {
		.bar {
			position: sticky;
			bottom: calc(var(--bar) + 0.5rem);
			z-index: 3;
			display: flex;
			justify-content: space-between;
			align-items: center;
			gap: 1rem;
			min-height: 3.25rem;
			margin-top: 1rem;
			padding: 0 1.125rem;
			border-radius: var(--radius-pill);
			background: var(--glass);
			box-shadow: var(--shadow);
			font-size: 0.9375rem;
		}

		.bar a {
			display: inline-flex;
			align-items: center;
			min-height: 2.75rem;
			color: var(--accent);
			font-weight: 500;
			text-decoration: none;
			white-space: nowrap;
		}
	}
</style>
