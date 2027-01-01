<script lang="ts">
	import type { Snippet } from 'svelte';

	/** One part of the last card: its name, its answer in a few words, and the rest in place. One is open at a time. */
	let { id, name, answer, warn = false, children }: {
		id: string;
		name: string;
		answer?: string;
		/** Missing or failed data, which shows without a tap. */
		warn?: boolean;
		children: Snippet;
	} = $props();

	function opened(event: Event & { currentTarget: HTMLDetailsElement }) {
		// A longer part above that closes would take this one out of view.
		if (event.currentTarget.open && event.currentTarget.getBoundingClientRect().top < 0) event.currentTarget.scrollIntoView();
	}
</script>

<details {id} name="closer" ontoggle={opened}>
	<summary>
		<span class="name">{name}</span>
		{#if answer}<span class={['small', warn ? 'warn' : 'muted']}>{answer}</span>{/if}
	</summary>
	<div class="block body">{@render children()}</div>
</details>

<style>
	details {
		min-width: 0;
		border-top: 1px solid var(--line);
		scroll-margin-top: 1rem;
	}
	summary {
		display: flex;
		align-items: baseline;
		flex-wrap: wrap;
		gap: 0 0.5625rem;
		min-height: 2.75rem;
		padding-block: 0.6875rem;
		cursor: pointer;
	}
	summary::before {
		align-self: center;
		margin-right: 0;
	}
	.name {
		flex: 1 0 auto;
		max-width: calc(100% - 2rem);
	}
	.small {
		/* Below the name, it starts where the name starts. */
		padding-inline-start: 1.125rem;
		font-variant-numeric: tabular-nums;
	}
	.warn {
		color: var(--warn);
	}
	/* A column, not a grid. The page says why. */
	.body {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
		padding-block: 0.25rem 1.25rem;
	}
	.body > :global(*) {
		min-width: 0;
	}
</style>
