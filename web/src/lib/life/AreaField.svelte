<script lang="ts">
	import { upper } from './saved.svelte.js';

	/** The area as a word. A tap takes one that is in use. */
	let { value = $bindable(), areas }: { value: string; areas: string[] } = $props();
	const id = $props.id();
</script>

<div class="field">
	<label for={id}>Area</label>
	<input {id} class="input" autocomplete="off" autocapitalize="none" maxlength="60" bind:value />
	{#if areas.length}
		<div class="known">
			{#each areas as area (area)}
				<label class="chip"><input type="radio" name="{id}-known" checked={value.trim().toLowerCase() === area} onchange={() => (value = area)} />{upper(area)}</label>
			{/each}
		</div>
	{/if}
</div>

<style>
	.known {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		padding-top: 0.375rem;
	}
	.known .chip {
		color: var(--text);
	}
	.known .chip:has(:checked) {
		color: var(--on-accent);
	}
</style>
