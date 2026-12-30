<script lang="ts">
	import { formatEur, formatMonth, formatWholeEur } from '#lib/finance-format.js';
	import { monthName, type Projection } from '#lib/life/scenario.js';

	let { scenario, flat, stress, annual, shock }: {
		scenario: Projection;
		flat: Projection;
		stress: Projection | null;
		annual: number;
		shock: string;
	} = $props();

	const width = 640;
	const height = 172;
	const end = $derived(scenario.points.length - 1);
	let cursor = $derived(end);
	const point = $derived(scenario.points[cursor]!);
	const peak = $derived(Math.max(1, ...[scenario, flat, stress].flatMap((run) => run?.points.map((p) => p.balance) ?? [])));
	const x = (index: number) => index / end * width;
	const y = (value: number) => height * (1 - value / peak);
	const line = (run: Projection) => run.points.map((p, i) => (i ? 'L' : 'M') + x(i).toFixed(2) + ',' + y(p.balance).toFixed(2)).join('');
	const selected = $derived(formatMonth(monthName(point.month)));
</script>

<div class="plot number">
	<div class="readout">
		<label for="inspect-month">{selected}</label>
		<strong>{formatEur(point.balance)}</strong>
	</div>
	<p class="muted small">{formatWholeEur(peak)}</p>
	<svg viewBox="0 -4 {width} {height + 8}" preserveAspectRatio="none" aria-hidden="true">
		<path class="grid" d="M0,0H{width} M0,{height/2}H{width} M0,{height}H{width}" />
		<path class="fill" d="{line(scenario)} L{width},{height} H0 Z" />
		{#if annual !== 0}<path class="flat" d={line(flat)} />{/if}
		{#if stress}<path class="stress" d={line(stress)} />{/if}
		<path class="main" d={line(scenario)} />
		{#each scenario.points as p, i (p.month)}
			{#if p.needed}
				<line class="deadline" x1={x(i)} x2={x(i)} y1="0" y2={height} />
			{/if}
		{/each}
		<line class="cursor" x1={x(cursor)} x2={x(cursor)} y1="0" y2={height} />
	</svg>
	<input id="inspect-month" type="range" min="0" max={end} step="1" bind:value={cursor} aria-valuetext={selected + ' · ' + formatEur(point.balance)} />
	<div class="readout muted small"><span>Now</span><span>{formatMonth(monthName(scenario.points[end]!.month))}</span></div>
	<div class="key small">
		<span>At {annual}%</span>
		{#if annual !== 0}<span class="flat">At 0% · {formatEur(flat.points[cursor]!.balance)}</span>{/if}
		{#if stress}<span class="stress">After a {shock}% fall · {formatEur(stress.points[cursor]!.balance)}</span>{/if}
	</div>
	{#if point.needed}<p class="small">Due this month · {formatEur(point.needed)}{point.gap ? ' · Short by ' + formatEur(point.gap) : ''}</p>{/if}
</div>

<style>
	.plot { min-inline-size: 0; }
	.readout, .key { display: flex; flex-wrap: wrap; gap: 0.375rem 1rem; }
	.readout { justify-content: space-between; align-items: baseline; }
	strong { font-size: 1.375rem; }
	svg { display: block; inline-size: 100%; block-size: clamp(8rem, 19vw, 14rem); overflow: visible; }
	path, line { fill: none; stroke: var(--accent); stroke-width: 2; vector-effect: non-scaling-stroke; }
	.fill { stroke: none; fill: var(--accent); opacity: 0.08; }
	.grid { stroke: var(--line); stroke-width: 1; }
	.deadline { stroke: currentColor; stroke-width: 1; opacity: 0.5; stroke-dasharray: 2 4; }
	.cursor { stroke: currentColor; stroke-width: 1; }
	.flat { stroke: var(--muted); stroke-dasharray: 6 4; }
	.stress { stroke: var(--warn); stroke-dasharray: 2 3; }
	.key { margin-block: 0.75rem; }
	.key span::before { content: ''; display: inline-block; inline-size: 1.25rem; border-block-start: 2px solid var(--accent); vertical-align: middle; margin-inline-end: 0.375rem; }
	.key .flat::before { border-block-start: 2px dashed var(--muted); }
	.key .stress::before { border-block-start: 2px dotted var(--warn); }
	input { display: block; inline-size: 100%; block-size: 3rem; margin: 0; accent-color: var(--accent); }
</style>
