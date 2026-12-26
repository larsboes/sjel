<script lang="ts">
	import favicon from '#lib/assets/favicon.svg';
	import ThemeToggle from '@workers/ui/ThemeToggle.svelte';
	import { provideTheme } from '@workers/ui/theme.svelte.js';
	import type { LayoutProps } from './$types';

	let { children, data }: LayoutProps = $props();
	provideTheme();
</script>

<svelte:head>
	<link rel="icon" href={favicon} />
	<title>{data.title}</title>
</svelte:head>

{#if !data.immersive}
	<ThemeToggle />
{/if}
{@render children()}

<style>
	@import '@workers/ui/tokens.css';
</style>
