<script lang="ts">
	import type { Workshop } from '#lib/server/projects/workshop.js';
	import { clock } from '#lib/projects/clock.js';
	import { factsOf, type Glance } from '#lib/projects/live.js';
	import { counted } from '#lib/ui/text.js';
	import Facts from './Facts.svelte';

	let { of, live = null }: { of: Workshop['repositories'][number]; live?: Glance | null } = $props();
</script>

<li class={['row', { opens: of.href }]}>
	<div>
		{#if of.href}<a class="name" href={of.href}>{of.name}</a>{:else}<span class="name">{of.name}</span>{/if}
		{#if live}<Facts of={factsOf(live, clock.now)} />{/if}
	</div>
	<span class="facts">
		{#if of.updates}<span class="updates">{counted(of.updates, 'update')}</span>{/if}
		{#if of.findings}<span>{counted(of.findings, 'finding')}</span>{/if}
		{#if !of.href}<span>Not in the inventory</span>{/if}
	</span>
</li>

<style>
	.name {
		overflow-wrap: anywhere;
	}
	.updates {
		color: var(--warn);
		font-weight: 550;
	}
</style>
