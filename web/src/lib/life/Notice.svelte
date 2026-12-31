<script lang="ts">
	import Undo from '#lib/records/Undo.svelte';
	import type { Saved } from './saved.svelte.js';

	/** What the last change did, above the bar, so the page does not jump. */
	let { saved }: { saved: Saved } = $props();
	const SHOWN = 8000;
	$effect(() => {
		// A problem has no undo and stays until the next change.
		if (!saved.message || !saved.batch) return;
		const timer = setTimeout(() => (saved.message = ''), SHOWN);
		return () => clearTimeout(timer);
	});
</script>

<div class="notice-bar glass"><Undo bind:message={saved.message} bind:batch={saved.batch} /></div>

<style>
	.notice-bar {
		position: fixed;
		z-index: 5;
		/* A page with a bar of its own sets `--above`. */
		inset: auto 0 calc(var(--bar) + var(--above, 0rem) + 0.75rem);
		width: max-content;
		max-width: min(30rem, 100vw - 2rem);
		margin: 0 auto;
		padding: 0.25rem 1rem;
		border-radius: 1.5rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
		font-size: 0.9375rem;
	}
	.notice-bar:not(:has(:global(p))) {
		visibility: hidden;
	}
	.notice-bar > :global([role='status']) {
		visibility: visible;
	}
	.notice-bar :global(p) {
		min-height: var(--target);
	}
	.notice-bar :global(p:has(button)) {
		margin-right: -0.75rem;
	}
</style>
