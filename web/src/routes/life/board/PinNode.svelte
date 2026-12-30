<script lang="ts">
	import { NodeResizer, type Node, type NodeProps } from '@xyflow/svelte';
	import Picture from '#lib/life/Picture.svelte';
	import type { Pin } from '#lib/server/life/views.js';
	import Icon from '#lib/trips/ui/Icon.svelte';

	type Data = { pin: Pin; arranging: boolean; chosen: boolean; highlighted: boolean; area: string; onresized: () => void };
	let { data, selected }: NodeProps<Node<Data, 'pin'>> = $props();
	const { pin } = $derived(data);
	const host = $derived(pin.url ? URL.parse(pin.url)?.hostname.replace(/^www\./, '') : '');
	const caption = $derived(pin.picture ? pin.why || pin.line : pin.why === pin.line ? '' : pin.why);
</script>

<NodeResizer isVisible={selected && data.arranging} minWidth={100} minHeight={70} keepAspectRatio={!!pin.picture} onResizeEnd={data.onresized} />
<div class={['pin', { words: !pin.picture, chosen: data.chosen || data.highlighted, arranging: data.arranging }]}>
	{#if pin.picture}
		<Picture id={pin.picture} />
		{#if caption}<span class="pane caption">{caption}</span>{/if}
	{:else}
		<b>{pin.line || pin.name}</b>
		{#if caption && caption !== pin.name}<span class="muted small">{caption}</span>{/if}
		{#if host}<span class="host small"><Icon name="link" />{host}</span>{/if}
	{/if}
	{#if data.chosen}<span class="mark"><Icon name="check" /></span>{/if}
</div>

<style>
	.pin {
		position: relative;
		width: 100%;
		height: 100%;
		border-radius: 1.375rem;
		box-shadow: var(--raise);
		cursor: pointer;
	}
	.words {
		display: flex;
		flex-direction: column;
		justify-content: center;
		gap: 0.375rem;
		padding: 1rem 1.125rem;
		background: var(--surface);
		line-height: 1.3;
		overflow: hidden;
	}
	b {
		font-size: 1.0625rem;
		font-weight: 600;
		letter-spacing: -0.012em;
		white-space: pre-line;
	}
	.host {
		display: flex;
		align-items: center;
		gap: 0.375rem;
		color: var(--accent);
	}
	.host :global(svg) {
		width: 1rem;
		height: 1rem;
	}
	.caption {
		position: absolute;
		inset: auto 0.4375rem 0.4375rem;
		display: -webkit-box;
		-webkit-box-orient: vertical;
		-webkit-line-clamp: 3;
		line-clamp: 3;
		max-height: calc(100% - 0.875rem);
		padding: 0.375rem 0.6875rem;
		border-radius: 0.9375rem;
		font-size: 0.8125rem;
		line-height: 1.35;
		overflow: hidden;
		transition: opacity var(--quick);
	}
	:global(.far) .caption {
		opacity: 0;
	}
	.chosen {
		outline: 3px solid var(--accent);
		outline-offset: 2px;
	}
	.arranging {
		cursor: grab;
	}
	.mark {
		position: absolute;
		top: 0.5rem;
		right: 0.5rem;
		display: grid;
		place-items: center;
		width: 1.75rem;
		height: 1.75rem;
		border-radius: 50%;
		background: var(--accent);
		color: var(--on-accent);
	}
</style>
