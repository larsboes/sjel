<script lang="ts">
	import { STATE_LABELS, STATUS_LABELS, type Option } from '../model.js';
	import { fieldRows } from '../custom.js';
	import { ageOf, hostOf, isPlanned, nightsOf, priceText } from '../options.js';
	import { formatDuration, formatRange } from '../time.js';
	import CompareTable, { UNKNOWN } from './CompareTable.svelte';
	import type { Planner } from './planner.svelte.js';

	type Props = { planner: Planner; options: Option[]; today: string; onopen: (id: string) => void; /** Opens the form that puts it into the plan. */ onchoose: (id: string) => void };
	let { planner, options, today, onopen, onchoose }: Props = $props();
	const MOST = 4;
	// svelte-ignore state_referenced_locally (the sheet starts with the first ones, and the owner changes them)
	let picked = $state(options.slice(0, 3).map((o) => o.id));
	const shown = $derived(options.filter((o) => picked.includes(o.id)));
	const toggle = (id: string) => (picked = picked.includes(id) ? picked.filter((p) => p !== id) : [...picked, id]);

	const ROWS: [string, (o: Option) => string | string[]][] = [
		['Price', (o) => (o.price_minor === null ? UNKNOWN : [priceText(o), o.price_note].filter(Boolean))],
		['Noted', (o) => (o.noted_on ? `${formatRange(o.noted_on, o.noted_on)}${ageOf(o, today).old ? ', old' : ''}` : '')],
		['Checked', (o) => STATE_LABELS[o.state]],
		['Time', (o) => [o.time, o.end_time].filter(Boolean).join(' – ') || UNKNOWN],
		['Duration', (o) => (o.minutes === null ? UNKNOWN : formatDuration(o.minutes * 60_000))],
		['Where', (o) => [o.location, o.destination].filter(Boolean).join(' → ') || UNKNOWN],
		['Nights', (o) => (o.stops.length ? String(nightsOf(o)) : UNKNOWN)],
		['Stops', (o) => o.stops.map((s) => `${s.name} ${s.nights}`)],
		['Status', (o) => (isPlanned(planner.view.plan, o) ? 'In the plan' : STATUS_LABELS[o.status])],
		['Note', (o) => o.note],
		['Link', (o) => hostOf(o.url)]
	];
	const rows = $derived([...ROWS.map(([label, read]) => ({ label, values: shown.map(read) })), ...fieldRows(planner.view.plan.custom, shown)]);
</script>

{#if options.length > 2}
	<fieldset>
		<legend class="muted small">Two to four entries</legend>
		{#each options as option (option.id)}
			{const on = $derived(picked.includes(option.id))}
			<label><input type="checkbox" checked={on} disabled={on ? shown.length <= 2 : shown.length >= MOST} onchange={() => toggle(option.id)} />{option.title}</label>
		{/each}
	</fieldset>
{/if}
<CompareTable columns={shown.map((o) => ({ id: o.id, title: o.title, main: isPlanned(planner.view.plan, o) }))} {rows} {onopen}>
	{#snippet action(id)}
		{const option = $derived(shown.find((o) => o.id === id)!)}
		{const settled = $derived(planner.readonly || isPlanned(planner.view.plan, option))}
		<button type="button" class="button" onclick={() => (settled ? onopen : onchoose)(id)}>{settled ? 'Open' : 'Choose…'}<span class="visually-hidden"> {option.title}</span></button>
	{/snippet}
</CompareTable>

<style>
	fieldset {
		display: grid;
		margin: 0 0 0.75rem;
		padding: 0;
		border: 0;
	}
	legend {
		padding: 0;
	}
	label {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: var(--target);
	}
	label:has(:disabled) {
		color: var(--muted);
	}
	input {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	@media (width >= 56rem) {
		fieldset {
			grid-template-columns: repeat(2, minmax(0, 1fr));
			gap: 0 1.5rem;
		}
	}
</style>
