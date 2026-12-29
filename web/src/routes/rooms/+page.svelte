<script lang="ts">
	import { counted } from '#lib/ui/text.js';
	import SmallPlan from './SmallPlan.svelte';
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
			<ul class="scans" role="list">
				{#each scans as { stamp, layouts, plan, ground, photo }, i (stamp)}
					<li class={['panel', { newest: i === 0 }]}>
						<div class="picture"><SmallPlan walls={plan.walls} pieces={plan.pieces} {ground} /></div>
						<div class="about">
							<h3><a class="name" href={address(flat, stamp)}>Scan of {when(stamp)}</a></h3>
							<p class="muted small">{counted(plan.pieces.length, 'piece')} of furniture{photo ? ' · Gaussian splat' : ''}</p>
							<!-- The name covers the card and opens the same page. -->
							{#if i === 0 || photo}<p class="button primary" aria-hidden="true">{photo ? 'Walk inside' : 'Explore in 3D'}</p>{/if}
							{#if layouts.length}
								<ul class="layouts" role="list" aria-label="Layouts">
									{#each layouts as { id, name } (id)}
										<li><a class="chip" href="{address(flat, stamp)}?layout={id}">{name}</a></li>
									{/each}
								</ul>
							{/if}
						</div>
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
		gap: 2rem;
	}
	.scans {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(18rem, 100%), 1fr));
		align-items: start;
		gap: 0.75rem;
	}
	.panel {
		position: relative;
		display: grid;
		gap: 1rem;
		transition: translate var(--quick);
	}
	.picture {
		height: 13rem;
	}
	.about {
		display: grid;
		justify-items: start;
		align-content: center;
		gap: 0.375rem;
	}
	.name {
		color: var(--text);
	}
	.name::after {
		content: '';
		position: absolute;
		inset: 0;
		border-radius: var(--radius);
	}
	.name:focus-visible {
		outline: none;
	}
	.name:focus-visible::after {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	.button {
		margin-top: 0.625rem;
	}
	.layouts {
		position: relative;
		z-index: 1;
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: 0.5rem;
	}
	.layouts a {
		text-decoration: none;
	}
	@media (hover: hover) and (prefers-reduced-motion: no-preference) {
		.panel:hover {
			translate: 0 -0.125rem;
		}
	}
	/* The newest scan leads. */
	@media (width >= 48rem) {
		.newest {
			grid-column: 1 / -1;
			grid-template-columns: minmax(0, 1.4fr) minmax(0, 1fr);
			gap: 2.5rem;
			padding: 2rem;
		}
		.newest .picture {
			height: clamp(16rem, 44dvh, 26rem);
		}
		.newest h3 {
			font-size: 1.5rem;
			letter-spacing: -0.02em;
		}
	}
</style>
