<script lang="ts">
	import { alternativesOf, findItem } from '../apply.js';
	import { impactOf, spanOf } from '../insights.js';
	import { fieldRows } from '../custom.js';
	import { nameOf, STATE_LABELS, type Item } from '../model.js';
	import { formatMoney } from '../money.js';
	import { formatDuration } from '../time.js';
	import CompareTable, { UNKNOWN } from './CompareTable.svelte';
	import type { Planner } from './planner.svelte.js';

	let { planner, id, onopen, onchosen }: { planner: Planner; id: string; onopen: (id: string) => void; onchosen: () => void } = $props();
	const view = $derived(planner.view);
	const found = $derived(findItem(view.plan, id));
	const options = $derived(found ? [found.item, ...alternativesOf(found.day, found.item.id)] : []);

	function effect(option: Item): string {
		if (option.alternative_to === null) return 'In the plan';
		try {
			return impactOf(view.plan, planner.preview([{ type: 'choose_item', item_id: option.id }])).join(', ') || 'No change to the total';
		} catch (problem) {
			return (problem as Error).message;
		}
	}
	const times = (i: Item) => [i.time, i.kind === 'stay' ? null : i.end_time].filter(Boolean).join(' – ') || UNKNOWN;
	const length = (i: Item) => {
		if (i.kind === 'stay') return `${i.end_days} ${i.end_days === 1 ? 'night' : 'nights'}`;
		const span = spanOf(view.plan, found!.day, i);
		return span?.end ? formatDuration(span.end - span.start) : i.minutes !== null ? formatDuration(i.minutes * 60_000) : UNKNOWN;
	};
	const ROWS: [string, (i: Item) => string][] = [
		['Time', times],
		['Length', length],
		['Where', (i) => [i.location, i.destination].filter(Boolean).join(' → ') || UNKNOWN],
		['Cost', (i) => (i.cost_minor === null ? UNKNOWN : formatMoney(i.cost_minor, i.currency))],
		['Status', (i) => STATE_LABELS[i.state]],
		['Note', (i) => i.notes],
		['Effect', effect]
	];
	const rows = $derived([...ROWS.map(([label, read]) => ({ label, values: options.map(read) })), ...fieldRows(view.plan.custom, options)]);
	async function choose(option: Item) {
		if (!(await planner.change(`Chose ${nameOf(option, view.places)}`, [{ type: 'choose_item', item_id: option.id }]))) onchosen();
	}
</script>

<CompareTable columns={options.map((o) => ({ id: o.id, title: nameOf(o, view.places), main: o.alternative_to === null }))} {rows} onopen={onopen}>
	{#snippet action(id)}
		{const option = $derived(options.find((o) => o.id === id)!)}
		{#if !planner.readonly && option.alternative_to !== null}<button type="button" class="button primary" onclick={() => choose(option)}>Choose<span class="visually-hidden"> {nameOf(option, view.places)}</span></button>{/if}
	{/snippet}
</CompareTable>
