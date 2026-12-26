<script lang="ts">
	import { page } from '$app/state';
	import type { Freshness } from '#lib/server/overview/views.js';
	import DataAge from './DataAge.svelte';
	import Tabs from './Tabs.svelte';

	let { age }: { age: Freshness } = $props();
	const LISTS = [
		{ href: '/tools', label: 'Technologies' },
		{ href: '/tools/repositories', label: 'Repositories' },
		{ href: '/tools/packages', label: 'Packages' },
		{ href: '/map', label: 'Map' }
	];
	const current = $derived(LISTS.find((l) => l.href === page.url.pathname)?.label ?? 'Tools');
</script>

<svelte:head><title>{current} · Tools · Sjel</title></svelte:head>

<div class="block">
	<h1>Tools</h1>
	<Tabs label="Lists of tools" tabs={LISTS} />
	<DataAge of={age} />
</div>
