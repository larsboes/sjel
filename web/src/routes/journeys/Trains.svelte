<script lang="ts">
	import type { Option } from '#lib/server/journeys/view.js';
	import { duration } from './device.js';

	/** The trains of a journey in one line, with the time for each change between them. */
	let { option }: { option: Option } = $props();
	const parts = $derived(option.parts.filter((part) => part.kind !== 'walk'));
</script>

<span class="trains">
	{#each parts as part, index (index)}
		{#if part.kind === 'ride'}
			<span class="line">{part.line}</span>
		{:else}
			<span class={['change', { short: part.short }]}>
				<span class="visually-hidden">{', change with '}</span>{part.short ? 'only ' : ''}{duration(part.minutes)}<span class="visually-hidden">{', '}</span>
			</span>
		{/if}
	{/each}
	{#if !option.changes}<span class="muted">direct</span>{/if}
</span>

<style>
	.trains {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0 0.5rem;
		font-size: 0.9375rem;
	}
	.line {
		white-space: nowrap;
	}
	.change {
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
		color: var(--muted);
		font-size: 0.8125rem;
		font-variant-numeric: tabular-nums;
		white-space: nowrap;
	}
	.change::before,
	.change::after {
		content: '';
		width: 0.5rem;
		height: 1px;
		background: currentColor;
	}
	.short {
		color: var(--warn);
		font-weight: 550;
	}
</style>
