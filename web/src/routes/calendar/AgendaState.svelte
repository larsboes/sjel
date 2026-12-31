<script lang="ts">
	import { formatClock } from '#lib/overview-time.js';
	import type { Agenda } from './agenda.svelte.js';

	/** The choice of calendars, and what is not known about the events. */
	let { agenda }: { agenda: Agenda } = $props();
	const { calendars, selected, sources, missing, hidden } = $derived(agenda);
</script>

<svelte:window onstorage={agenda.changedElsewhere} />

{#if agenda.message}
	<p class="muted small" role="status">{agenda.message}</p>
{:else if agenda.schedule}
	{#if agenda.oldFrom}<p class="old small" role="status">Calendar unavailable. Events from {formatClock(agenda.oldFrom)}.</p>{/if}
	{#if missing.length}
		<p class="old small" role="status">Incomplete schedule. Unavailable: {missing.map((c) => c.name).join(', ')}.</p>
	{/if}
	{#if calendars.length && !selected.length}<p role="status">No calendars selected.</p>{/if}
	{#if calendars.length}
		<details>
			<summary class="small muted">Calendars · {selected.length} of {calendars.length}</summary>
			<div class="choices">
				{#each calendars as calendar (calendar.key)}
					<label class="chip">
						<input
							type="checkbox"
							checked={sources.has(calendar.key)}
							onchange={(e) => agenda.hide(e.currentTarget.checked ? hidden.filter((key) => key !== calendar.key) : [...hidden, calendar.key])}
						/>
						{calendar.name}{calendar.primary ? ' · Primary' : ''}{calendar.available ? '' : ' · Unavailable'}
					</label>
				{/each}
				<button type="button" class="button quiet" disabled={!hidden.length} onclick={() => agenda.hide([])}>Show all</button>
			</div>
			<p class="small muted">Applies to Home and the whole calendar in this browser.</p>
		</details>
	{:else}
		<p class="muted small">Primary calendar only. Reconnect Google to include other calendars.</p>
	{/if}
{/if}

<style>
	summary {
		width: fit-content;
		min-height: var(--target);
		line-height: var(--target);
		cursor: pointer;
	}
	.choices {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
		padding-block: 0.25rem 0.5rem;
	}
	.chip {
		overflow-wrap: anywhere;
		white-space: normal;
	}
	.old {
		color: var(--warn);
		font-weight: 550;
		overflow-wrap: anywhere;
	}
</style>
