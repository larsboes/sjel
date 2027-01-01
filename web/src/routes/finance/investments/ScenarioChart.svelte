<script lang="ts">
	import { formatEur, formatMonth } from '#lib/finance-format.js';
	import { monthName, type Projection } from '#lib/life/scenario.js';
	import Plot, { type Scale } from './Plot.svelte';

	let { scenario, flat, stress, annual, shock }: {
		scenario: Projection;
		flat: Projection;
		stress: Projection | null;
		annual: number;
		shock: string;
	} = $props();

	const end = $derived(scenario.points.length - 1);
	let index = $derived(end);
	const point = $derived(scenario.points[index]!);
	const peak = $derived(Math.max(1, ...[scenario, flat, stress].flatMap((run) => run?.points.map((p) => p.balance) ?? [])));
	const at = $derived(scenario.points.map((p) => Date.parse(monthName(p.month))));
	const selected = $derived(formatMonth(monthName(point.month)));
	const line = ({ x, y }: Scale, run: Projection) => run.points.map((p, i) => `${i ? 'L' : 'M'}${x(at[i]!).toFixed(1)},${y(p.balance).toFixed(1)}`).join('');
</script>

<div class="block number">
	<div class="readout">
		<span>{selected} · assumed, not a forecast</span>
		<strong>{formatEur(point.balance)}</strong>
	</div>
	<Plot bind:index {at} low={0} high={peak} value={point.balance} label="Month in the projection" says={`${selected} · ${formatEur(point.balance)}`}>
		{#snippet children(scale)}
			{#each scenario.points as p, i (p.month)}
				{#if p.needed}<line x1={scale.x(at[i]!)} x2={scale.x(at[i]!)} y1={scale.top} y2={scale.bottom} />{/if}
			{/each}
			{#if annual !== 0}<path class="flat" d={line(scale, flat)} />{/if}
			{#if stress}<path class="stress" d={line(scale, stress)} />{/if}
			<path d={line(scale, scenario)} />
		{/snippet}
	</Plot>
	<div class="key small">
		<span>At {annual}%</span>
		{#if annual !== 0}<span class="flat">At 0% · {formatEur(flat.points[index]!.balance)}</span>{/if}
		{#if stress}<span class="stress">After a {shock}% fall · {formatEur(stress.points[index]!.balance)}</span>{/if}
	</div>
	{#if point.needed}<p class="small">Due this month · {formatEur(point.needed)}{point.gap ? ' · Short by ' + formatEur(point.gap) : ''}</p>{/if}
</div>

<style>
	.readout, .key { display: flex; flex-wrap: wrap; gap: 0.375rem 1rem; }
	.readout { justify-content: space-between; align-items: baseline; }
	strong { font-size: 1.375rem; }
	path { fill: none; stroke: var(--accent); stroke-width: 2; stroke-linejoin: round; }
	path.flat { stroke: var(--muted); stroke-dasharray: 6 4; }
	path.stress { stroke: var(--warn); stroke-dasharray: 2 3; }
	line { stroke: var(--muted); opacity: 0.6; stroke-dasharray: 2 4; }
	.key span::before { content: ''; display: inline-block; inline-size: 1.25rem; border-block-start: 2px solid var(--accent); vertical-align: middle; margin-inline-end: 0.375rem; }
	.key .flat::before { border-block-start: 2px dashed var(--muted); }
	.key .stress::before { border-block-start: 2px dotted var(--warn); }
</style>
