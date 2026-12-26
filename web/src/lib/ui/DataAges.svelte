<script lang="ts">
	import type { Freshness } from '#lib/server/overview/views.js';
	import DataAge from './DataAge.svelte';

	/** The age of several sources. More than one old source share one warning. */
	let { of }: { of: Freshness[] } = $props();
	const old = $derived(of.filter(({ state }) => state === 'old'));
	const others = $derived(old.length > 1 ? of.filter(({ state }) => state !== 'old') : of);
</script>

{#if old.length > 1}
	<p class="notice">
		<strong>This data is old.</strong>
		{old.map(({ label, age }) => `${label}: measured ${age}`).join('. ')}. Run <code>web/push-snapshots</code> on the Mac.
	</p>
{/if}
{#each others as source (source.name)}<DataAge of={source} />{/each}
