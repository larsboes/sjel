<script lang="ts">
	import type { Saved } from '#lib/life/saved.svelte.js';
	import RecordPage from '#lib/records/RecordPage.svelte';
	import { formatRange } from '#lib/trips/time.js';

	let { data } = $props();
	const uid = $props.id();
	let trip = $state('');
	const change = (saved: Saved, values: Record<string, string>, done: string) => saved.change('places', [{ id: data.record.id, revision: data.record.revision, values }], done);
	async function add(event: SubmitEvent, saved: Saved) {
		event.preventDefault();
		const chosen = data.open.find(({ id }) => id === trip);
		if (chosen && (await change(saved, { save_for_trip: chosen.id }, `Saved for “${chosen.title}”.`))) trip = '';
	}
</script>

<RecordPage {data}>
	{#snippet lead(saved)}
		{#if data.trips.length || data.open.length}
			<section class="block" aria-labelledby="{uid}-trips">
				<h2 id="{uid}-trips">Trips</h2>
				{#if data.trips.length}
					<ul class="rows" role="list">
						{#each data.trips as one (one.id)}
							<li class="opens">
								<a class="name" href="/trips/{encodeURIComponent(one.id)}">{one.title}</a>
								{#if one.saved && one.home === 'app'}<button type="button" class="button quiet above" disabled={saved.busy} aria-label="Remove from “{one.title}”" onclick={() => change(saved, { unsave_for_trip: one.id }, `Removed from “${one.title}”.`)}>Remove</button>
								{:else}<span class="muted small">{one.saved ? 'Saved' : 'In the plan'}</span>{/if}
							</li>
						{/each}
					</ul>
				{/if}
				{#if data.open.length}
					<form onsubmit={(event) => add(event, saved)}>
						<select class="input" aria-label="Trip" bind:value={trip}>
							<option value="">Save for a trip…</option>
							{#each data.open as { id, title, start, end } (id)}<option value={id}>{title}{start ? ` · ${formatRange(start, end)}` : ''}</option>{/each}
						</select>
						<button class="button" disabled={saved.busy || !trip}>Save</button>
					</form>
				{/if}
			</section>
		{/if}
	{/snippet}
</RecordPage>

<style>
	li {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
	}
	/* Over the link that fills the row. */
	.above {
		position: relative;
		z-index: 1;
	}
	form {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	select {
		flex: 1 1 12rem;
		min-width: 0;
		max-width: 24rem;
	}
</style>
