<script lang="ts">
	import type { Shown } from './selection.js';

	let { event, now }: { event: Shown; now: number } = $props();
	const running = $derived(!event.allDay && event.from <= now && now < event.until);
</script>

<li class={['opens', { running }]}>
	<span class="when number">{event.when}</span>
	<div>
		{#if event.url}
			<a class="name" href={event.url} rel="noreferrer">{event.title}</a>
		{:else}
			<span class="name">{event.title}</span>
		{/if}
		<p class="muted small">{running ? 'Now · ' : ''}{event.names.join(' · ')}</p>
	</div>
</li>

<style>
	li {
		display: grid;
		grid-template-columns: 6.25rem minmax(0, 1fr);
		gap: 0.75rem;
	}
	.when {
		padding-top: 0.0625rem;
		color: var(--muted);
		font-size: 0.9375rem;
	}
	.running .when {
		color: var(--accent);
		font-weight: 620;
	}
	.name,
	p {
		overflow-wrap: anywhere;
	}
</style>
