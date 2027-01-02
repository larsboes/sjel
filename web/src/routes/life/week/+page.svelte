<script lang="ts">
	import { onMount, tick, untrack } from 'svelte';
	import { refreshAll, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import { formatAge, formatClock, formatTime, ZONE } from '#lib/overview-time.js';
	import { send } from '#lib/records/send.js';
	import type { Card } from '#lib/server/life/cards.js';
	import { localTime } from '#lib/trips/time.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import Changes from './Changes.svelte';
	import Events from './Events.svelte';
	import Goals from './Goals.svelte';
	import Ideas from './Ideas.svelte';
	import Load from './Load.svelte';
	import Projects from './Projects.svelte';
	import System from './System.svelte';
	import Tasks from './Tasks.svelte';
	import Trips from './Trips.svelte';

	let { data } = $props();
	const saved = new Saved();

	/** The order of the review, with the short name and the question of each card. */
	const TITLES: Record<Card['id'], [name: string, question: string]> = {
		done: ['Done', 'What did you finish?'],
		late: ['Late', 'What is late?'],
		week: ['Next seven days', 'Does the week fit?'],
		goals: ['Goals', 'What moves your goals?'],
		projects: ['Projects', 'Which project is stuck?'],
		ideas: ['Ideas', 'Which idea gets a try?'],
		events: ['Events', 'Go or not?'],
		trips: ['Trips', 'Are you ready to go?'],
		system: ['System', 'What needs a look?'],
		seen: ['Changes', 'Have you seen every change?']
	};
	const ORDER = Object.keys(TITLES) as Card['id'][];
	const byId = $derived(new Map(data.cards.map((card) => [card.id, card])));
	/** A card that was on the page stays there when its last question is answered, so the others keep their place. */
	const met = new Set<Card['id']>();
	const ids = $derived.by(() => {
		for (const { id } of data.cards) met.add(id);
		return ORDER.filter((id) => met.has(id));
	});

	const asked = untrack(() => page.url.searchParams.get('card'));
	let current = $state<Card['id']>(untrack(() => data.cards.find(({ id }) => id === asked)?.id ?? data.cards[0]!.id));
	const at = $derived(ids.indexOf(current));
	const last = $derived(at === ids.length - 1);
	let track = $state<HTMLElement>();
	let ready = $state(false);
	/** While the page itself scrolls to a card, other places do not count. It ends when the row rests on that card. */
	let going = false;
	/** Only after a move, so a screen reader does not hear the first card twice. */
	let said = $state('');

	const left = (index: number) => (track?.children[index] as HTMLElement | undefined)?.offsetLeft ?? 0;
	const align = (behavior: ScrollBehavior) => track?.scrollTo({ left: left(at) - left(0), behavior });
	/** The places are whole pixels and the scroll is not. */
	const rests = () => Math.abs(track!.scrollLeft - left(at) + left(0)) <= 2;
	const still = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

	function choose(id: Card['id']) {
		if (id === current) return;
		current = id;
		said = `${ids.indexOf(id) + 1} of ${ids.length}: ${TITLES[id][1]}`;
		const url = new URL(page.url.href);
		url.searchParams.set('card', id);
		replaceState(url, page.state);
		// The next card starts at its top, also after a long one.
		const top = track!.getBoundingClientRect().top;
		if (top < 0) scrollBy({ top: top - 16, behavior: 'instant' });
	}
	async function go(id: Card['id'] | undefined) {
		if (!id || id === current) return;
		going = true;
		choose(id);
		await tick();
		align(still() ? 'instant' : 'smooth');
		settle();
	}
	/** The browser moves the row by itself when the window changes. That is no swipe, so the card stays. */
	function hold() {
		if (going || !track) return;
		going = true;
		align('instant');
		settle();
	}
	let timer: ReturnType<typeof setTimeout>;
	/** Safari before 26.2 has no `scrollend`, so a short pause without a scroll says the same everywhere. */
	function settle() {
		clearTimeout(timer);
		timer = setTimeout(() => {
			if (!track) return;
			if (going) {
				// A busy device starts the scroll late, and the browser can then snap back to the card before. So look again after each correction.
				going = !rests();
				if (going) (align('instant'), settle());
				return;
			}
			const step = track.children.length > 1 ? left(1) - left(0) : track.clientWidth;
			const near = ids[Math.round(track.scrollLeft / step)];
			if (near) choose(near);
		}, 120);
	}
	// A card that comes or goes, and a new width, move the places of the cards.
	$effect(() => {
		void ids;
		untrack(hold);
	});
	onMount(() => {
		ready = true;
		return () => clearTimeout(timer);
	});
	function key(event: KeyboardEvent) {
		if (event.defaultPrevented || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
		if ((event.target as HTMLElement).closest('input, select, textarea, dialog, [popover]')) return;
		const move = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
		if (!move) return;
		event.preventDefault();
		void go(ids[at + move]);
	}

	let busy = $state(false);
	let problem = $state('');
	let marked = $state(false);
	async function mark(undo: boolean) {
		if (busy) return;
		busy = true;
		problem = '';
		const answer = await send('POST', '/api/life/week', { revision: data.revision, undo });
		if ('problem' in answer) problem = answer.stale ? 'New changes arrived meanwhile. They are in the list now.' : answer.problem;
		else marked = !undo;
		if (!('problem' in answer) || answer.stale) await refreshAll();
		busy = false;
	}
	const dayOf = (time: number) => localTime(time, ZONE).date;
	const doneCount = $derived.by(() => {
		const card = byId.get('done');
		return card?.id === 'done' ? card.finished.length : 0;
	});
	const decisionsLeft = $derived.by(() => {
		const late = byId.get('late');
		const events = byId.get('events');
		return (late?.id === 'late' ? late.tasks.length + late.projects.length : 0) + (events?.id === 'events' ? events.events.length : 0);
	});
	/** The clock is enough for today. An older copy also says its age. */
	const when = (time: number) => (dayOf(time) === dayOf(data.made) ? `read ${formatClock(time)}` : `from ${formatTime(time)}, ${formatAge(time, data.made)}`);
	const STATES = { ok: '', old: 'Old', missing: 'No data yet', unreadable: 'Not readable' };
</script>

<svelte:head><title>Weekly review · Life · Sjel</title></svelte:head>
<svelte:window onkeydown={key} onresize={hold} />

<div class="page">
	<header>
		<a class="back" href="/life">Life</a>
		<h1>Weekly review</h1>
		<p class="small muted number">{doneCount} done · {decisionsLeft ? `${decisionsLeft} ${decisionsLeft === 1 ? 'decision' : 'decisions'} left` : 'nothing waiting'}</p>
	</header>

	<nav aria-label="Cards of the review">
		<ol role="list">
			{#each ids as id, i (id)}
				<li><button type="button" class={{ past: i < at }} aria-current={id === current ? 'step' : undefined} onclick={() => go(id)}><span>{TITLES[id][0]}</span></button></li>
			{/each}
		</ol>
	</nav>

	<!-- The cards sit in one row that the browser scrolls, so a swipe works like everywhere else. -->
	<div class={['track', { ready }]} bind:this={track} onscroll={settle}>
		{#each ids as id, i (id)}
			{const card = $derived(byId.get(id))}
			<div class="card" role="group" aria-roledescription="card" aria-label="{i + 1} of {ids.length}" inert={id !== current}>
				<h2>{marked && id === 'seen' ? 'Reviewed' : TITLES[id][1]}</h2>
				{#if !card}
					<p class="settled"><Icon name="check" />Nothing is left here.</p>
				{:else}
					<div class="content">
						{#if card.id === 'done'}<Changes since={card.since} entries={card.finished} finished />
						{:else if card.id === 'late'}<Tasks tasks={card.tasks} projects={card.projects} {saved} />
						{:else if card.id === 'week'}<Load {card} {saved} hours={data.hours} active={id === current} />
						{:else if card.id === 'goals'}<Goals {card} {saved} />
						{:else if card.id === 'projects'}<Projects projects={card.stuck} {saved} />
						{:else if card.id === 'ideas'}<Ideas ideas={card.ideas} {saved} />
						{:else if card.id === 'events'}<Events events={card.events} {saved} />
						{:else if card.id === 'trips'}<Trips trips={card.trips} />
						{:else if card.id === 'system'}<System {card} />
						{:else if marked}<p class="settled"><Icon name="check" />The next review starts with what changes from now on.</p>
						{:else}<Changes since={card.since} first={card.first} entries={card.entries} />{/if}
					</div>
					<ul class="sources small" role="list" aria-label="Sources">
						{#each card.sources as { label, href, state, at: time } (label)}
							<li class={{ warn: state !== 'ok' }}><a {href}>{label}</a>{STATES[state] && ` · ${STATES[state]}`}{time === null ? '' : ` · ${when(time)}`}</li>
						{/each}
					</ul>
				{/if}
			</div>
		{/each}
	</div>

	{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
	<div class="bar glass">
		<button type="button" class="button icon" aria-label="Card before" aria-disabled={at === 0} onclick={() => go(ids[at - 1])}><Icon name="left" /></button>
		<span class="muted number">{at + 1} of {ids.length}</span>
		{#if last && data.canUndo}<button type="button" class="button quiet undo" disabled={busy} onclick={() => mark(true)}>Undo review</button>{/if}
		{#if !last}<button type="button" class="button primary" onclick={() => go(ids[at + 1])}>Next</button>
		{:else if marked}<a class="button primary" href="/life">Close</a>
		{:else}<button type="button" class="button primary" disabled={busy} onclick={() => mark(false)}>Mark reviewed</button>{/if}
	</div>
	<p class="visually-hidden" role="status">{said}</p>
</div>

<Notice {saved} />

<style>
	/* The page fills the screen, so the bar with Next stays at one place from card to card. */
	.page {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
		min-height: calc(100svh - var(--bar) - env(safe-area-inset-top) - 3.25rem);
	}
	/* The notice of a change stands above the bar of the cards. */
	:global(main:has(.track)) {
		--above: calc(var(--target) + 1.25rem);
	}
	.back {
		line-height: var(--target);
		text-decoration: none;
	}
	h1 {
		font-size: 1.0625rem;
		letter-spacing: -0.012em;
	}
	header {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
	}
	/* On a phone: one short line for each card. */
	nav ol {
		display: flex;
		gap: 0.375rem;
	}
	nav li {
		flex: 1;
		min-width: 0;
	}
	nav button {
		position: relative;
		display: block;
		width: 100%;
		height: 1.5rem;
		padding: 0;
		border: 0;
		background: none;
		color: var(--muted);
		cursor: pointer;
	}
	nav button::before {
		content: '';
		position: absolute;
		inset: 0.625rem 0 auto;
		height: 0.25rem;
		border-radius: 1rem;
		background: var(--fill-strong);
		transition: background-color var(--quick);
	}
	nav .past::before {
		background: color-mix(in oklab, var(--accent) 45%, transparent);
	}
	nav [aria-current]::before {
		inset-block-start: 0.5rem;
		height: 0.5rem;
		background: var(--accent);
	}
	nav span {
		position: absolute;
		overflow: hidden;
		width: 1px;
		height: 1px;
		clip-path: inset(50%);
	}

	.track {
		position: relative;
		display: grid;
		flex: 1 0 auto;
		grid-auto-flow: column;
		grid-auto-columns: 100%;
		gap: 0.75rem;
		/* Room for the shadow of the card, which the scroll area would cut. */
		margin: -0.5rem calc(-1 * var(--gutter)) -1.5rem;
		padding: 0.5rem var(--gutter) 2.5rem;
		overflow-x: auto;
		overflow-y: hidden;
		overscroll-behavior-x: contain;
		scroll-snap-type: x mandatory;
		scroll-padding-inline: var(--gutter);
		scrollbar-width: none;
	}
	.card {
		display: flex;
		flex-direction: column;
		gap: 1rem;
		min-width: 0;
		padding: 1.375rem var(--inset) var(--inset);
		border-radius: 1.875rem;
		background: var(--card);
		box-shadow: var(--raise);
		scroll-snap-align: start;
		scroll-snap-stop: always;
		overflow-wrap: anywhere;
	}
	/* Only the card on the screen sets the height of the row. */
	.card[inert] {
		contain: size;
		overflow: clip;
		opacity: 0.55;
	}
	.ready .card {
		transition: opacity var(--quick);
	}
	h2 {
		font-size: clamp(1.625rem, 1.4rem + 1vw, 2.125rem);
		font-weight: 680;
		letter-spacing: -0.035em;
		line-height: 1.1;
	}
	.content {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	/* The rows of a card reach its edge, as in a panel. */
	.card :global(.rows) {
		margin-inline: calc(-1 * var(--inset));
		background: none;
		box-shadow: none;
	}
	.card :global(.rows a.name:not(:hover)) {
		color: var(--text);
	}
	.card :global(.answers) {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: 0.5rem;
	}
	.card :global(.answers > .button:not(.icon)) {
		padding-left: 0.8125rem;
		padding-right: 0.8125rem;
		font-size: 0.875rem;
	}
	.card :global(summary) {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
	.settled {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		color: var(--muted);
	}
	.settled :global(svg) {
		color: var(--accent);
	}
	.sources {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1rem;
		margin-top: auto;
		padding-top: 0.75rem;
		border-top: 1px solid var(--line);
		color: var(--muted);
	}
	.sources li {
		line-height: 1.75rem;
	}
	.sources a {
		color: inherit;
	}
	.warn {
		color: var(--warn);
		font-weight: 550;
	}
	.bar {
		position: sticky;
		z-index: 2;
		bottom: calc(var(--bar) + 0.625rem);
		display: flex;
		align-items: center;
		gap: 0.5rem;
		width: 100%;
		max-width: 30rem;
		/* Closer to the edge than the padding of the page, also at the end of a long card. */
		margin: 0 auto -1.375rem;
		padding: 0.375rem;
		border-radius: 2rem;
		background: var(--glass);
		box-shadow: var(--shadow);
	}
	.bar .number {
		margin-inline-end: auto;
		font-size: 0.9375rem;
	}
	.bar .primary {
		min-width: 6.5rem;
	}
	.bar [aria-disabled='true'] {
		opacity: 0.4;
		cursor: default;
	}
	.undo {
		padding-inline: 0.625rem;
	}

	/* With room, the names of the cards stand beside the card. */
	@media (width >= 56rem) {
		.page {
			display: grid;
			grid-template: auto 1fr auto auto / 12rem minmax(0, 44rem);
			justify-content: center;
			gap: 0.75rem 2rem;
			min-height: min(100svh - 3.25rem, 44rem);
		}
		header {
			grid-column: 1 / -1;
		}
		.track,
		.notice,
		.bar {
			grid-column: 2;
		}
		.track {
			grid-row: 2;
		}
		.bar {
			grid-row: 4;
		}
		.track {
			margin-inline: -1rem;
			padding-inline: 1rem;
			scroll-padding-inline: 1rem;
		}
		.card {
			padding: 1.75rem 1.75rem 1.25rem;
			--inset: 1.75rem;
		}
		nav {
			grid-row: 2;
			align-self: start;
			position: sticky;
			top: 1rem;
		}
		nav ol {
			display: grid;
			gap: 0.125rem;
		}
		nav button {
			height: auto;
			min-height: var(--target);
			padding: 0 0.875rem 0 1.625rem;
			border-radius: 1.125rem;
			font-size: 0.9375rem;
			font-weight: 540;
			text-align: left;
		}
		nav button:hover {
			background: var(--fill);
		}
		nav button::before,
		nav [aria-current]::before {
			inset: 0 auto 0 0.75rem;
			width: 0.375rem;
			height: 0.375rem;
			margin-block: auto;
		}
		nav [aria-current] {
			background: var(--control);
			color: var(--text);
		}
		nav span {
			position: static;
			width: auto;
			height: auto;
			clip-path: none;
		}
	}
</style>
