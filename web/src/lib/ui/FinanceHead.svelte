<script lang="ts">
	import { page } from '$app/state';
	import type { Freshness } from '#lib/server/overview/views.js';
	import DataAge from './DataAge.svelte';
	import Tabs from './Tabs.svelte';

	let {
		age,
		heading = 'Finance',
		back
	}: {
		age?: Freshness;
		heading?: string;
		/** The page that this one stands behind. It takes the place of the tabs. */
		back?: { href: string; label: string };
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
	{#if back}<p><a class="back" href={back.href}>{back.label}</a></p>{/if}
	<h1>{heading}</h1>
	{#if !back}<Tabs label="Finance views" tabs={TABS} />{/if}
	{#if age}<DataAge of={age} />{/if}
</div>
