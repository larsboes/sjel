<script lang="ts">
	import { page } from '$app/state';
	import type { Freshness } from '#lib/server/overview/views.js';
	import DataAge from './DataAge.svelte';
	import Tabs from './Tabs.svelte';

	let {
		age,
		heading = 'Tools'
	}: {
		age?: Freshness;
		heading?: string;
	} = $props();
	const LISTS = [
		{ href: '/map', label: 'Map' },
		{ href: '/tools', label: 'Technologies' },
		{ href: '/tools/repositories', label: 'Repositories' },
		{ href: '/reading', label: 'Reading' },
		{ href: '/tools/packages', label: 'Packages' },
		{ href: '/security', label: 'Security' }
	];
	const current = $derived(LISTS.find((l) => l.href === page.url.pathname)?.label ?? heading);
</script>

<svelte:head><title>{current === 'Tools' ? '' : `${current} · `}Tools · Sjel</title></svelte:head>

<div class="block">
	<h1>{heading}</h1>
	<Tabs label="Workshop views" tabs={LISTS} />
	{#if age}<DataAge of={age} />{/if}
</div>
