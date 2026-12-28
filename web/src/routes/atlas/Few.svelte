<script lang="ts" generics="T">
	// A list that shows its first entries. The rest opens in place.
	import type { Snippet } from 'svelte';

	let { items, first = 8, row }: { items: T[]; first?: number; row: Snippet<[T]> } = $props();
</script>

{#snippet list(some: T[])}
	<ul>
		{#each some as item, i (i)}<li>{@render row(item)}</li>{/each}
	</ul>
{/snippet}

{@render list(items.slice(0, first))}
{#if items.length > first}
	<details>
		<summary>{items.length - first} more</summary>
		{@render list(items.slice(first))}
	</details>
{/if}

<style>
	ul {
		list-style: none;
		margin: 0;
		padding: 0;
	}

	li {
		padding-block: 0.25rem;
		font-size: 0.875rem;
		line-height: 1.35;
		overflow-wrap: break-word;
	}

	summary {
		width: fit-content;
		padding-block: 0.35rem;
		font-size: 0.8125rem;
		color: var(--muted);
		text-decoration: underline;
		text-decoration-color: var(--outline);
		text-underline-offset: 3px;
		cursor: pointer;
		list-style: none;
	}

	summary::-webkit-details-marker,
	[open] > summary {
		display: none;
	}
</style>
