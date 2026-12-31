<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import Picture from '#lib/life/Picture.svelte';
	import { phaseOf, pickCurrent } from '#lib/trips/insights.js';
	import type { TripSummary } from '#lib/trips/model.js';
	import { lengthText, windowsText } from '#lib/trips/possible.js';
	import { formatRange } from '#lib/trips/time.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import NewTrip from '#lib/trips/ui/NewTrip.svelte';
	import { keepCopy } from '#lib/trips/ui/offline.js';
	import { send } from '#lib/trips/ui/planner.svelte.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	let creates = $state(false);
	let menu: HTMLElement;
	onMount(keepCopy);
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			creates = true;
			replaceState('', {});
		});
	});

	const first = $derived(pickCurrent(data.trips.filter((t) => !t.newer), data.now));
	const rest = $derived(data.trips.filter((t) => t !== first && !t.newer));
	const of = (state: string) => rest.filter((t) => t.status !== 'cancelled' && phaseOf(t, data.now).state === state);
	const byStart = (a: TripSummary, b: TripSummary) => (a.start ?? '').localeCompare(b.start ?? '') || a.title.localeCompare(b.title);
	const coming = $derived([...of('running'), ...of('upcoming')].sort(byStart));
	const ideas = $derived(of('undated').sort(byStart));
	const past = $derived([...of('past'), ...rest.filter((t) => t.status === 'cancelled')].sort(byStart).reverse());
	const newer = $derived(data.trips.filter((t) => t.newer));
	const known = $derived(data.trips.filter((t) => !t.newer));
	const justDeleted = $derived(data.deleted.find((t) => t.id === data.justDeleted));
	const when = (trip: TripSummary) => [trip.start || !trip.windows.length ? formatRange(trip.start, trip.end) : windowsText(trip.windows), trip.start ? '' : lengthText(trip.length)].filter(Boolean).join(' · ');
	let error = $state('');
	async function bringBack(trip: TripSummary) {
		error = '';
		try {
			await send(`/api/trips/${encodeURIComponent(trip.id)}/undelete`);
			// Without the parameter, so the notice goes away too.
			await goto('/trips', { replaceState: true, invalidateAll: true });
		} catch (problem) {
			error = (problem as Error).message;
		}
	}
	/** The shortest way to compare is beside the trips that are still open. */
	const comparesAt = $derived(known.length < 2 ? '' : ideas.length ? 'ideas' : coming.length ? 'coming' : 'past');
	const href = (trip: TripSummary) => `/trips/${encodeURIComponent(trip.id)}`;
</script>

<svelte:head><title>Trips · Sjel</title></svelte:head>

{#snippet head(title: string, id: string)}
	<div class="line"><h2>{title}</h2>{#if comparesAt === id}<a href="/trips/compare">Compare</a>{/if}</div>
{/snippet}

{#snippet list(trips: TripSummary[])}
	{const pictured = $derived(trips.some((trip) => trip.picture))}
	<ul class="rows" role="list">
		{#each trips as trip (trip.id)}
			<li class="opens trip">
				{#if pictured}<div class="thumb"><Picture id={trip.picture} /></div>{/if}
				<div class="row">
					<a class="name" href={href(trip)}>{trip.title}</a>
					<span class="facts">
						<span>{when(trip)}</span>
						{#if trip.status === 'cancelled'}<span>Cancelled</span>{/if}
						{#if trip.sample}<span>Sample</span>{/if}
						{#if trip.home === 'vault'}<span>Vault</span>{/if}
					</span>
				</div>
			</li>
		{/each}
	</ul>
{/snippet}

<div class="page-head">
	<h1>Trips</h1>
	<div class="actions">
		<a class="button icon" data-sveltekit-reload href="/explore/map" aria-label="Travel map"><Icon name="activity" /></a>
		<button type="button" class="button primary icon" aria-label="Add" popovertarget="add"><Icon name="plus" /></button>
		<div id="add" popover="auto" class="glass" bind:this={menu}>
			<button type="button" onclick={() => { menu.hidePopover(); creates = true; }}><Icon name="plus" />New trip</button>
			<a href="/journeys"><Icon name="transport" />{data.trains ? 'Trains' : 'Add a train'}</a>
		</div>
	</div>
</div>

{#if justDeleted}
	<p class="notice deleted" role="status"><span>Deleted “{justDeleted.title}”.</span><button type="button" class="button" onclick={() => bringBack(justDeleted)}>Undo</button></p>
{/if}
{#if error}<p class="problem" role="alert">{error}</p>{/if}
{#if first}
	{const phase = $derived(phaseOf(first, data.now))}
	<a class={['first', { pictured: first.picture }]} href={href(first)}>
		{#if first.picture}<Picture id={first.picture} large />{/if}
		<span class={{ pane: first.picture }}>
			<span class="when">{phase.text}</span>
			<span class="title">{first.title}</span>
			<span class="days">{formatRange(first.start, first.end)} · {counted(first.days, 'day')}</span>
		</span>
	</a>
{/if}
{#if coming.length}<section class="block">{@render head('Later', 'coming')}{@render list(coming)}</section>{/if}
{#if ideas.length}<section class="block">{@render head('No dates yet', 'ideas')}{@render list(ideas)}</section>{/if}
{#if past.length}<section class="block">{@render head('Past', 'past')}{@render list(past)}</section>{/if}
{#if newer.length}
	<section class="block">
		<h2>Needs a newer version of the app</h2>
		<ul class="rows" role="list">{#each newer as trip (trip.id)}<li class="row"><span>{trip.title}</span></li>{/each}</ul>
		<p class="muted small">A newer version saved these trips. Nothing is lost, and this version does not change them.</p>
	</section>
{/if}
{#if !data.trips.length}<p class="empty">No trips yet. Create the first one.</p>{/if}
{#if data.trips.some((t) => t.home === 'vault')}<p class="muted small">Trips marked “Vault” are read-only here. Change them in Obsidian. All others live in Sjel.</p>{/if}
{#if data.deleted.length}
	<details>
		<summary>Deleted ({data.deleted.length})</summary>
		<ul class="rows" role="list">
			{#each data.deleted as trip (trip.id)}<li class="row back"><span>{trip.title}</span><button type="button" class="button" onclick={() => bringBack(trip)}>Bring back<span class="visually-hidden"> {trip.title}</span></button></li>{/each}
		</ul>
	</details>
{/if}

{#if creates}<Sheet title="New trip" onclose={() => (creates = false)}><NewTrip /></Sheet>{/if}

<style>
	.actions .primary {
		background: var(--accent);
		color: var(--on-accent);
	}
	/* Below its button. A browser without anchors shows it as a sheet at the lower edge. */
	[popover] {
		inset: auto 0.75rem calc(5.5rem + env(safe-area-inset-bottom));
		width: auto;
		margin: 0;
		padding: 0.375rem;
		border: 0;
		border-radius: 1.375rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
		color: var(--text);
	}
	@supports (position-area: block-end) {
		[popover] {
			inset: auto;
			min-width: 12rem;
			margin-block: 0.5rem;
			position-area: block-end span-inline-start;
		}
	}
	[popover] > * {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		width: 100%;
		min-height: 2.75rem;
		padding: 0 1rem 0 0.75rem;
		border: 0;
		border-radius: 1rem;
		background: none;
		color: inherit;
		font-weight: 560;
		text-decoration: none;
		cursor: pointer;
	}
	[popover] > :hover {
		background: var(--fill);
	}
	.line {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
	}
	.line a {
		padding-block: 0.75rem;
		margin-block: -0.75rem;
	}
	.trip {
		display: flex;
		align-items: center;
		gap: 0.875rem;
	}
	.trip > .row {
		flex: 1;
		min-width: 0;
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.875rem;
		height: 2.875rem;
		border-radius: 0.875rem;
	}
	.deleted {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
	}
	.deleted span {
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.problem {
		color: var(--danger);
	}
	.back {
		align-items: center;
	}
	summary {
		min-height: var(--target);
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
	.first {
		display: grid;
		gap: 0.25rem;
		padding: clamp(1.125rem, 4vw, 1.75rem);
		border-radius: 1.5rem;
		background: var(--deep-paint);
		box-shadow: var(--deep-shadow);
		color: var(--on-deep);
		text-decoration: none;
		transition: scale var(--spring);
	}
	.first > span {
		display: grid;
		gap: 0.25rem;
	}
	.first.pictured {
		position: relative;
		align-content: end;
		min-height: min(24rem, 52svh);
		padding: 0.75rem;
		border-radius: 1.875rem;
		box-shadow: var(--raise);
		overflow: clip;
	}
	.first > .pane {
		position: relative;
		padding: 0.875rem 1.125rem 1rem;
	}
	.first:active {
		scale: 0.985;
	}
	.first:hover .title {
		text-decoration: underline;
		text-decoration-thickness: 1px;
		text-underline-offset: 0.2em;
	}
	.when,
	.days {
		color: var(--on-deep-muted);
		font-weight: 560;
	}
	.title {
		font-size: 1.625rem;
		font-weight: 660;
		letter-spacing: -0.025em;
		line-height: 1.2;
	}
</style>
