<script lang="ts">
	import type { Node, NodeProps } from '@xyflow/svelte';
	import { upper } from '#lib/life/saved.svelte.js';

	let { data }: NodeProps<Node<{ area: string }, 'field'>> = $props();
</script>

<div><h2>{upper(data.area)}</h2></div>

<style>
	div {
		width: 100%;
		height: 100%;
		padding: 0.875rem 1.25rem;
		border-radius: 2.25rem;
		background: var(--card);
		box-shadow: var(--shine);
	}
	h2 {
		font-size: 2rem;
		letter-spacing: -0.03em;
		line-height: 1.2;
		white-space: nowrap;
		transform-origin: 0 50%;
		transition: scale var(--spring);
	}
	/* The names stay readable from far away. */
	:global(.far) h2 {
		scale: 1.5;
	}
</style>
