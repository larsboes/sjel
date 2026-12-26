<script lang="ts">
	import type { Snippet } from 'svelte';
	import Tabs from '#lib/ui/Tabs.svelte';

	let { title, editable, full, children }: { title: string; editable: boolean; /** The page uses the whole width. */ full?: boolean; children?: Snippet } = $props();
	const TABS = [
		{ href: '/gear', label: 'Items' },
		{ href: '/gear/wishlist', label: 'Wishlist' },
		{ href: '/gear/packing', label: 'Packing' },
		{ href: '/rooms', label: 'Rooms' }
	];
</script>

<svelte:head><title>{title} · Gear · Sjel</title></svelte:head>

<div class="block" data-full={full ? '' : undefined}>
	<div class="page-head">
		<h1>Gear</h1>
		{#if children}<div class="actions">{@render children()}</div>{/if}
	</div>
	<Tabs label="Views of the gear" tabs={TABS} />
	{#if !editable}
		<p class="muted small">Read-only, because the vault still owns the items. Change them in the vault.</p>
	{/if}
</div>
