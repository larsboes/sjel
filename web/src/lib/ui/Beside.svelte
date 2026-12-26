<script lang="ts" generics="T">
	import type { Snippet } from 'svelte';
	import { tick } from 'svelte';
	import { preloadData } from '$app/navigation';

	type Props = {
		/** The page of the open row, or an empty text. */
		href: string;
		name: string;
		/** Another value reads the page again. */
		version: unknown;
		close: () => void;
		children: Snippet;
		detail: Snippet<[T]>;
	};
	let { href, name, version, close, children, detail }: Props = $props();
	let list: HTMLElement;
	let loaded = $state.raw<{ href: string; data: T | null }>();
	$effect(() => {
		void version;
		if (!href) return;
		const wanted = href;
		let over = false;
		const show = (data: T | null) => { if (!over) loaded = { href: wanted, data }; };
		preloadData(wanted).then(
			(result) => show(result.type === 'loaded' && result.status === 200 ? (result.data as T) : null),
			() => show(null)
		);
		return () => { over = true; };
	});
	// The list gets narrower for the panel, so the open row can move out of sight.
	$effect(() => {
		if (href) void tick().then(() => list.querySelector('.chosen')?.scrollIntoView({ block: 'nearest' }));
	});
</script>

<div class={['split', { open: href }]}>
	<div class="list" bind:this={list}>{@render children()}</div>
	{#if href}
		<aside class="panel" aria-label={name}>
			<div class="top">
				<h2 aria-live="polite">{name}</h2>
				<button type="button" class="button icon" aria-label="Close {name}" onclick={close}><svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="m7 7 10 10M17 7 7 17" /></svg></button>
			</div>
			{#if loaded?.href === href}
				{#if loaded.data}{@render detail(loaded.data)}{:else}<p class="muted">This cannot be shown here now.</p>{/if}
			{/if}
			<p><a class="button" {href}>Open the page</a></p>
		</aside>
	{/if}
</div>

<style>
	.split,
	.list {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 2rem;
	}
	.open {
		grid-template-columns: minmax(0, 1fr) 23rem;
		align-items: start;
		gap: 1.25rem;
	}
	aside {
		position: sticky;
		top: 1rem;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
		max-height: calc(100dvh - 2rem);
		overflow-y: auto;
		overscroll-behavior: contain;
	}
	/* No box inside the box. */
	aside :global(.panel) {
		padding: 0;
		background: none;
		box-shadow: none;
	}
	.top {
		display: flex;
		align-items: start;
		justify-content: space-between;
		gap: 0.5rem;
	}
	h2 {
		font-size: 1.25rem;
		overflow-wrap: anywhere;
	}
	.top .button {
		margin: -0.25rem -0.375rem 0 0;
	}
</style>
