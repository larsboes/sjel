<script lang="ts">
	import { untrack } from 'svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import type { Hours } from '#lib/hours.js';
	import { ZONE } from '#lib/overview-time.js';
	import { localTime, longDay } from '#lib/trips/time.js';
	import { Agenda } from './agenda.svelte.js';
	import AgendaState from './AgendaState.svelte';
	import EventRow from './EventRow.svelte';
	import WeekGrid from './WeekGrid.svelte';

	let { start, days = 1, hours = [] }: { start: string; days?: number; hours?: Hours[] } = $props();
	const agenda = new Agenda();
	const wide = new MediaQuery('width >= 68rem', false);
	let visible = $state<DocumentVisibilityState>();
	$effect(() => {
		if (visible !== 'visible') return;
		const [from, count] = [start, days];
		return untrack(() => agenda.watch(from, count));
	});
	const shown = $derived(agenda.schedule?.days ?? []);
	const today = $derived(localTime(agenda.checked, ZONE).date);
</script>

<svelte:document bind:visibilityState={visible} />

{#if agenda.schedule && (agenda.selected.length || !agenda.calendars.length)}
	{#if wide.current && shown.length > 1}
		<WeekGrid {agenda} {hours} />
	{:else}
		<div class={['days', { busy: agenda.busy }]} aria-busy={agenda.busy}>
			{#each shown as day (day.date)}
				{const events = $derived(agenda.events(day))}
				<section class="block">
					<!-- While another day loads, the heading says which day these events belong to. -->
					{#if shown.length > 1 || day.date !== start}
						<h3 class={{ today: day.date === today }}><a href="/calendar?date={day.date}">{longDay(day.date)}</a></h3>
					{/if}
					{#if events.length}
						<ul class="rows" role="list">
							{#each events as event, i (i)}<EventRow {event} now={agenda.checked} />{/each}
						</ul>
					{:else}
						<p class="muted small">{agenda.missing.length ? 'Schedule incomplete' : 'No events'}</p>
					{/if}
				</section>
			{/each}
		</div>
	{/if}
{/if}
<div><AgendaState {agenda} /></div>

<style>
	.days {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
		transition: opacity var(--quick);
	}
	.busy {
		opacity: 0.55;
	}
	h3 a {
		color: var(--text);
		text-decoration: none;
	}
	.today a {
		color: var(--accent);
	}
</style>
