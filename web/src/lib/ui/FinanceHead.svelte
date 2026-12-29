<script lang="ts">
	import { page } from '$app/state';
	import type { Freshness } from '#lib/server/overview/views.js';
	import DataAge from './DataAge.svelte';
	import Tabs from './Tabs.svelte';

	let {
		age,
		heading = 'Finance'
	}: {
		age?: Freshness;
		heading?: string;
	} = $props();

	const TABS = [
		{ href: '/finance', label: 'Overview' },
		{ href: '/finance/investments', label: 'Investments' },
		{ href: '/finance/taxes', label: 'Taxes' }
	];
	const current = $derived(TABS.find((t) => t.href === page.url.pathname)?.label ?? heading);
</script>

<svelte:head><title>{current === 'Finance' ? '' : `${current} · `}Finance · Sjel</title></svelte:head>

<div class="block">
	<h1>{heading}</h1>
	<Tabs label="Finance views" tabs={TABS} />
	{#if age}<DataAge of={age} />{/if}
</div>
