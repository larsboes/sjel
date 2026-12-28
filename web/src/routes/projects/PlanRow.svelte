<script lang="ts">
	import type { NoteRow } from '#lib/server/overview/notes.js';
	import { counted } from '#lib/ui/text.js';

	/** A project with its next step. The main one of a group carries the heading of the group. */
	let { of, main = false }: { of: NoteRow; main?: boolean } = $props();
</script>

<li class="row opens">
	<div>
		<svelte:element this={main ? 'h2' : 'p'}><a class="name" href={of.href}>{of.name}</a></svelte:element>
		{#if of.next}<p class="muted small next">{of.next}</p>{/if}
	</div>
	<span class="facts">
		{#if of.status !== 'active'}<span class="tag">{of.status}</span>{/if}
		{#if of.overdue}<span class="overdue">{of.overdue} overdue</span>{/if}
		{#if of.tasks > of.overdue}<span>{counted(of.tasks, 'task')}</span>{/if}
	</span>
</li>

<style>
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
