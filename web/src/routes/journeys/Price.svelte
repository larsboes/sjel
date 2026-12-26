<script lang="ts">
	import type { Option } from '#lib/server/journeys/view.js';
	import { euro } from './device.js';

	/** A price that the provider does not know is never shown as free or as within the budget. */
	let { option, maxEur }: { option: Option; maxEur: number | null } = $props();
</script>

{#if option.price === null}
	<span>{maxEur === null ? 'No price known' : `No price known, so your ${euro(maxEur)} budget is not checked`}</span>
{:else}
	<span class={{ over: option.budget === 'over_budget' }}>
		{euro(option.price)}{option.fare ? ` ${option.fare}` : ''}{option.budget && maxEur !== null
			? `, ${option.budget === 'within_budget' ? 'within' : 'over'} your ${euro(maxEur)} budget`
			: ''}
	</span>
{/if}

<style>
	.over {
		color: var(--warn);
	}
</style>
