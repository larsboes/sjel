<script lang="ts">
	import { when } from './when.js';

	let { data } = $props();
	const flats = $derived([...Map.groupBy(data.scans, (s) => s.flat)]);
	const address = (flat: string, stamp: string) => `/rooms/${encodeURIComponent(flat)}/${stamp}`;
</script>

<svelte:head><title>Rooms · Sjel</title></svelte:head>

<h1 data-full>Rooms</h1>
<!-- The page of a room has its own content security policy, which only a full page load brings. -->
<div class="flats" data-sveltekit-reload>
{#each flats as [flat, scans] (flat)}
	<section class="block">
		<h2>{flat}</h2>
		<ul class="rows" role="list">
			{#each scans as { stamp, layouts } (stamp)}
				<li>
					<a class="name" href={address(flat, stamp)}>Scan of {when(stamp)}</a>
					{#if layouts.length}
						<ul class="layouts" role="list" aria-label="Layouts">
							{#each layouts as { id, name } (id)}
								<li><a class="button" href="{address(flat, stamp)}?layout={id}">{name}</a></li>
							{/each}
						</ul>
					{/if}
				</li>
			{/each}
		</ul>
	</section>
{:else}
	<p class="empty">No scans yet. The iPhone scans a room, and the plan appears here after its upload.</p>
{/each}
</div>

<style>
	.flats {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(22rem, 100%), 1fr));
		align-items: start;
		gap: 2rem 1.25rem;
	}
	a.name:not(:hover) {
		color: var(--text);
	}
	.layouts {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: 0.5rem;
	}
</style>
