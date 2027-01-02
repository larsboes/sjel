<script lang="ts">
	import type { NoteRow } from '#lib/server/overview/notes.js';
	import Mark from './Mark.svelte';
	import { clock } from '#lib/projects/clock.js';
	import { factsOf, type Glance } from '#lib/projects/live.js';
	import { counted } from '#lib/ui/text.js';
	import Facts from './Facts.svelte';

	/** A project with its next step. The main one of a group carries the heading of the group. */
	let { of, main = false, picture = '', led = false, live }: { of: NoteRow; main?: boolean; picture?: string; /** The page leads with its step already. */ led?: boolean; live?: Glance } = $props();
</script>

<li class={['opens', { waits: !of.next && !main }]}>
	{#if main || picture}<Mark name={of.name} {picture} />{/if}
	<div class="row">
	<div>
		<svelte:element this={main ? 'h2' : 'p'}><a class="name" href={of.href}>{of.name}</a></svelte:element>
		{#if of.next && !led}<p class="next">{of.next}</p>{/if}
		{#if live}<Facts of={factsOf(live, clock.now)} />{/if}
	</div>
	<span class="facts">
		{#if of.status !== 'active'}<span class="tag">{of.status}</span>{/if}
		{#if of.overdue}<span class="overdue">{of.overdue} overdue</span>{/if}
		{#if of.tasks > of.overdue}<span>{counted(of.tasks, 'task')}</span>{/if}
	</span>
	</div>
</li>

<style>
	li {
		display: flex;
		align-items: center;
		gap: 0.875rem;
	}
	.row {
		flex: 1;
		min-width: 0;
	}
	h2 .name {
		font-weight: inherit;
	}
	/* Nothing is next here, so the name steps back. */
	.waits .name:not(:hover) {
		color: var(--muted);
	}
	.next {
		display: -webkit-box;
		overflow: hidden;
		-webkit-box-orient: vertical;
		-webkit-line-clamp: 2;
		line-clamp: 2;
	}
	.overdue {
		color: var(--warn);
		font-weight: 550;
	}
</style>
