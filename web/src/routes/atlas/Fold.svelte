<script lang="ts">
	// A title with a number. What is below it opens in place.
	import type { Snippet } from 'svelte';
	import Shape, { type Form } from './Shape.svelte';

	let {
		title,
		n,
		form,
		tone = 'calm',
		hint,
		open = false,
		element = $bindable(),
		children
	}: {
		title: string;
		n: number;
		form?: Form;
		tone?: 'calm' | 'attention' | 'alarm';
		/** The key that opens it. */
		hint?: string;
		open?: boolean;
		element?: HTMLDetailsElement;
		children: Snippet;
	} = $props();
</script>

<details {open} bind:this={element}>
	<summary class={tone}>
		{#if form}<Shape {form} />{/if}
		<span>{title}</span>
		{#if hint}<kbd>{hint}</kbd>{/if}
		<span class="number">{n}</span>
	</summary>
	<div class="content">{@render children()}</div>
</details>

<style>
	details {
		border-top: 1px solid var(--line);
	}

	summary {
		display: flex;
		align-items: center;
		gap: 0.45rem;
		min-height: 2.25rem;
		font-size: 0.875rem;
		font-weight: 500;
		line-height: 1.3;
		cursor: pointer;
		list-style: none;
		border-radius: 0.5rem;
	}

	summary::-webkit-details-marker {
		display: none;
	}

	summary::before {
		content: none;
	}

	summary:hover {
		color: var(--accent);
	}

	summary :global(svg) {
		color: var(--accent);
	}
	.attention :global(svg) {
		color: var(--attention);
	}
	.alarm :global(svg) {
		color: var(--alarm);
	}

	kbd {
		padding: 0.05rem 0.4rem;
		border: 1px solid var(--line);
		border-radius: 0.35rem;
		font-size: 0.75rem;
		color: var(--muted);
	}

	.number {
		margin-inline-start: auto;
		font-weight: 400;
		font-variant-numeric: tabular-nums;
		color: var(--muted);
	}

	.number::after {
		content: '';
		display: inline-block;
		width: 0.35rem;
		height: 0.35rem;
		margin: 0 0.15rem 0.12rem 0.55rem;
		border: solid currentColor;
		border-width: 0 1.5px 1.5px 0;
		rotate: -45deg;
	}

	[open] > summary > .number::after {
		rotate: 45deg;
	}

	.content {
		padding-bottom: 0.6rem;
	}

	@media (pointer: coarse) {
		summary {
			min-height: 2.75rem;
		}

		kbd {
			display: none;
		}
	}
</style>
