<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';
	import type { CardOf } from '#lib/server/life/cards.js';
	import { formatRange } from '#lib/trips/time.js';

	let { trips }: { trips: CardOf<'trips'>['trips'] } = $props();
</script>

<ul class="rows" role="list">
	{#each trips as trip (trip.id)}
		<li class="opens">
			<div class="thumb"><Picture id={trip.picture} /></div>
			<div>
				<a class="name" href={trip.href}>{trip.title}</a>
				<p class="facts"><span>{trip.phase}</span><span>{formatRange(trip.start, trip.end)}</span></p>
				{#if trip.open.length}
					<ul class="small" role="list">{#each trip.open as text (text)}<li>{text}</li>{/each}</ul>
				{:else}<p class="small muted">Nothing is open.</p>{/if}
			</div>
		</li>
	{/each}
</ul>

<style>
	.opens {
		display: flex;
		align-items: flex-start;
		gap: 0.875rem;
	}
	.opens > div:last-child {
		min-width: 0;
	}
	.thumb {
		position: relative;
		flex: none;
		width: 3.5rem;
		height: 3.5rem;
		border-radius: 1rem;
	}
	.small {
		margin-top: 0.25rem;
	}
</style>
