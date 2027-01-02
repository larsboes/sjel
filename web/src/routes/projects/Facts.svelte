<script lang="ts">
	import type { Fact } from '#lib/projects/live.js';
	import Pulse from './Pulse.svelte';

	/** One line, such as `Claude is working · checks passed · 12 minutes ago`. */
	let { of }: { of: Fact[] } = $props();
</script>

{#if of.length}<p class="small muted">{#each of as { text, tone }, i (i)}{i ? ' · ' : ''}<span class={tone}><Pulse {tone} />{text}</span>{/each}</p>{/if}

<style>
	p {
		overflow-wrap: anywhere;
		font-variant-numeric: tabular-nums;
	}
	span {
		display: inline-block;
		max-width: 100%;
	}
	.runs,
	.failed {
		color: var(--text);
		font-weight: 550;
	}
</style>
