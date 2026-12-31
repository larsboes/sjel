<script lang="ts">
	import type { Workshop } from '#lib/server/projects/workshop.js';
	import { counted } from '#lib/ui/text.js';

	let { of }: { of: Workshop['repositories'][number] } = $props();
</script>

<li class={['row', { opens: of.href }]}>
	{#if of.href}<a class="name" href={of.href}>{of.name}</a>{:else}<span class="name">{of.name}</span>{/if}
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
