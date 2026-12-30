<script lang="ts">
	import type { Years } from '#lib/server/life/views.js';

	/** The year of a goal. Without one it is for someday. */
	let { by, years, disabled = false, onchange }: { by: number | null; years: Years; disabled?: boolean; onchange: (by: number | null) => void } = $props();
	const id = $props.id();
	const options = $derived([...new Set([by, years.next, years.next + 1, null])].sort((a, b) => (a ?? 9999) - (b ?? 9999)));
</script>

<div class="segments" role="radiogroup" aria-label="When">
	{#each options as year (year)}
		<label class="number"><input type="radio" name={id} checked={year === by} {disabled} onchange={() => onchange(year)} />{year ?? 'Someday'}</label>
	{/each}
</div>

<style>
	.segments {
		justify-self: start;
	}
</style>
