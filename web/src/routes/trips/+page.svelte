<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { phaseOf, pickCurrent } from '#lib/trips/insights.js';
	import type { TripSummary } from '#lib/trips/model.js';
	import { lengthText, windowsText } from '#lib/trips/possible.js';
	import { formatRange } from '#lib/trips/time.js';
	import NewTrip from '#lib/trips/ui/NewTrip.svelte';
	import { keepCopy } from '#lib/trips/ui/offline.js';
	import { send } from '#lib/trips/ui/planner.svelte.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	let creates = $state(false);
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
	const href = (trip: TripSummary) => `/trips/${encodeURIComponent(trip.id)}`;
</script>

<svelte:head><title>Trips · Sjel</title></svelte:head>

{#snippet list(trips: TripSummary[])}
	<ul class="rows" role="list">
		{#each trips as trip (trip.id)}
			<li class="row opens">
				<a class="name" href={href(trip)}>{trip.title}</a>
				<span class="facts">
					<span>{when(trip)}</span>
					{#if trip.status === 'cancelled'}<span>Cancelled</span>{/if}
					{#if trip.sample}<span>Sample</span>{/if}
					{#if trip.home === 'vault'}<span>Vault</span>{/if}
				</span>
			</li>
		{/each}
	</ul>
{/snippet}

<div class="head">
	<h1>Trips</h1>
	<a class="button" data-sveltekit-reload href="/explore?view=map">Travel map</a>
	<a class="trains" href="/journeys">{data.trains ? 'Trains' : 'Add a train'}</a>
	<div class="actions">
		{#if known.length > 1}<a class="button" href="/trips/compare">Compare</a>{/if}
		<button type="button" class="button primary" onclick={() => (creates = true)}>New trip</button>
	</div>
</div>

{#if justDeleted}
	<p class="notice deleted" role="status"><span>Deleted “{justDeleted.title}”.</span><button type="button" class="button" onclick={() => bringBack(justDeleted)}>Undo</button></p>
{/if}
{#if error}<p class="problem" role="alert">{error}</p>{/if}
{#if first}
	{const phase = $derived(phaseOf(first, data.now))}
	<a class="first" href={href(first)}>
		<span class="when">{phase.text}</span>
		<span class="title">{first.title}</span>
		<span class="days">{formatRange(first.start, first.end)} · {counted(first.days, 'day')}</span>
	</a>
{/if}
{#if coming.length}<section class="block"><h2>Later</h2>{@render list(coming)}</section>{/if}
{#if ideas.length}<section class="block"><h2>No dates yet</h2>{@render list(ideas)}</section>{/if}
{#if past.length}<section class="block"><h2>Past</h2>{@render list(past)}</section>{/if}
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
	.head {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
	}
	.trains {
		align-content: center;
		min-height: var(--target);
		margin-inline-end: auto;
	}
	.actions {
		display: flex;
		gap: 0.5rem;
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
