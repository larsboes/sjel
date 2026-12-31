<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';
	import { phaseOf } from '#lib/trips/insights.js';
	import { formatRange } from '#lib/trips/time.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import { someOf } from '#lib/ui/text.js';
	import type { Current } from './moment.js';

	/** The trip that runs or comes next. The next stop is in `Now`. */
	let { trip: current, readable, now, pictured }: { trip: Current | null; readable: boolean; now: number; /** Shows the picture of the trip, when it has one. */ pictured: boolean } = $props();
	const today = $derived(current?.today);
	const href = $derived(`/trips/${encodeURIComponent(current?.trip.id ?? '')}`);
</script>

{#if current}
	{const { trip } = $derived(current)}
	{const picture = $derived(pictured ? trip.picture : '')}
	<div class={{ picture }}>
		{#if picture}<Picture id={picture} large />{/if}
		<div class={{ pane: picture }}>
			<p class="phase">{phaseOf(trip, now).text}</p>
			<h2><a {href}>{trip.title}</a></h2>
			<p class="muted small">{formatRange(trip.start, trip.end)}</p>
		</div>
	</div>
	{#if today?.stay}<p><Icon name="stay" /><span>{today.stay.name} <span class="muted">{today.stay.text}</span></span></p>{/if}
	{#if today?.bare}<p class="warn"><Icon name="alert" />No stay for tonight</p>{/if}
	{#if today?.conflicts.length}<p class="warn"><Icon name="alert" /><span>Times do not fit today: {someOf(today.conflicts)}</span></p>{/if}
	<div class="links">
		<a class="button" {href}>{today ? 'Open the plan' : 'Open the trip'}</a>
		{#if today?.packing}
			<a class="button" href="{href}?view=packing">{today.packing.total ? `Packed ${today.packing.packed} of ${today.packing.total}` : 'Packing list'}</a>
		{/if}
	</div>
{:else}
	<h2><a href="/trips">Trips</a></h2>
	<p class="muted">{readable ? 'No trip is planned.' : 'The trips cannot be read now.'}</p>
{/if}

<style>
	/* The picture reaches the edges of the card around it. */
	.picture {
		position: relative;
		display: grid;
		align-items: end;
		min-height: 13rem;
		margin: calc(-1 * var(--inset)) calc(-1 * var(--inset)) 0.25rem;
		padding: 0.625rem;
		border-radius: var(--radius);
	}
	.pane {
		position: relative;
		padding: 0.75rem 1rem;
	}
	h2 {
		font-size: 1.25rem;
		line-height: 1.25;
	}
	h2 a {
		color: inherit;
		text-decoration: none;
	}
	h2 a:hover {
		color: var(--accent);
	}
	.phase {
		color: var(--accent);
		font-size: 0.9375rem;
		font-weight: 620;
	}
	p:has(> :global(.icon)) {
		display: flex;
		gap: 0.5rem;
	}
	p > :global(.icon) {
		margin-top: 0.125rem;
		color: var(--muted);
	}
	.warn,
	.warn > :global(.icon) {
		color: var(--warn);
		font-weight: 550;
	}
	.links {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		margin-top: 0.25rem;
	}
	.button {
		flex: 1 1 8rem;
	}
</style>
