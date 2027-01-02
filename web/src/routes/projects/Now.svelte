<script lang="ts">
	import { clock } from '#lib/projects/clock.js';
	import { happening, type Glance } from '#lib/projects/live.js';
	import Facts from './Facts.svelte';

	/** Only what runs or failed. Without that it is not there. */
	let { of }: { of: { name: string; href: string; glance: Glance }[] } = $props();
	const rows = $derived(of.map((one) => ({ ...one, facts: happening(one.glance, clock.now) })).filter(({ facts }) => facts.length));
</script>

{#if rows.length}
	<section class="panel" aria-labelledby="now" data-full>
		<h2 id="now">Now</h2>
		<ul role="list">{#each rows as { name, href, facts } (href)}<li><a class="name" {href}>{name}</a><Facts of={facts} /></li>{/each}</ul>
	</section>
{/if}

<style>
	section {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1.75rem;
		padding-block: 0.5rem;
	}
	h2 {
		line-height: var(--target);
	}
	ul {
		display: flex;
		flex: 1 1 14rem;
		flex-wrap: wrap;
		gap: 0 1.75rem;
		min-width: 0;
	}
	li {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		column-gap: 0.625rem;
		min-width: 0;
		min-height: var(--target);
	}
	a {
		overflow-wrap: anywhere;
		line-height: var(--target);
	}
	a:not(:hover) {
		color: var(--text);
	}
</style>
