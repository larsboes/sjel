<script lang="ts">
	import { page } from '$app/state';

	let { shown, count }: { shown: number; count: number } = $props();
	const STEP = 100;
	const href = $derived.by(() => {
		const query = new URLSearchParams(page.url.search);
		query.set('show', String(shown + STEP));
		return `?${query}`;
	});
</script>

{#if shown < count}
	<p>
		<a {href} data-sveltekit-reset="false" data-sveltekit-replacestate
			>Show {Math.min(STEP, count - shown)} more</a
		>
	</p>
{/if}

<style>
	a {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
	}
</style>
