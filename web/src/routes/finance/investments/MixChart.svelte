<script lang="ts" module>
	export type Line = { kind: 'world' | 'theme' | 'mix' | 'other'; name: string; values: number[] };
</script>

<script lang="ts">
	import { formatMonth, formatWholeEur } from '#lib/finance-format.js';
	import { nearest } from './axis.js';
	import Plot, { type Scale } from './Plot.svelte';

	/** What 100 € became. Each line has one value for each time in `at`. */
	let { at, lines, falls, low }: {
		at: number[];
		lines: Line[];
		/** The past falls, as soft bands. */
		falls: { from: number; to: number }[];
		/** The low of the chosen fall, where the position starts. Without it, the position starts at the end. */
		low: number | null;
	} = $props();

	const start = $derived(low === null ? at.length - 1 : nearest(at, low));
	// The position stays while the share changes, and starts again with another stretch of time.
	let index = $derived(at.length ? start : 0);
	const values = $derived(lines.flatMap((l) => l.values));
	const bands = $derived(falls.map((f) => ({ from: Math.max(f.from, at[0]!), to: Math.min(f.to, at.at(-1)!) })).filter((b) => b.to > b.from));
	const month = (time: number) => formatMonth(new Date(time).toISOString());
	const euros = (l: Line) => formatWholeEur(String(l.values[index] ?? ''));
	const says = $derived([month(at[index]!), ...lines.map((l) => `${l.name} ${euros(l)}`)].join(' · '));
	const path = ({ x, y }: Scale, run: number[]) => run.map((value, i) => `${i ? 'L' : 'M'}${x(at[i]!).toFixed(1)},${y(value).toFixed(1)}`).join('');
</script>

<div class="chart">
	<dl class="number">
		{#each lines as l (l.kind)}
			<div><dt class={l.kind}>{l.name}</dt><dd>{euros(l)}</dd></div>
		{/each}
	</dl>
	<p class="muted small number">{month(at[index]!)}, from 100 € in {month(at[0]!)}</p>
	<Plot bind:index {at} low={Math.min(...values)} high={Math.max(...values)} value={lines.find((l) => l.kind === 'mix')?.values[index] ?? null}
		label="Month in the mix chart" {says}>
		{#snippet children(scale)}
			{#each bands as band (band.from)}
				{const left = $derived(scale.x(band.from))}
				<rect x={left} y={scale.top} width={Math.max(2, scale.x(band.to) - left)} height={scale.bottom - scale.top} />
			{/each}
			{#each lines as l (l.kind)}<path class={l.kind} d={path(scale, l.values)} />{/each}
		{/snippet}
	</Plot>
</div>

<style>
	.chart {
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
		min-width: 0;
	}
	dl {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem 1rem;
		margin: 0;
	}
	/* Equal columns, so that a longer value moves nothing. */
	dl > div {
		display: flex;
		flex: 1 1 5rem;
		flex-direction: column;
		min-width: 0;
	}
	/* Four stand two by two. */
	dl:has(> :nth-child(4)) > div {
		flex-basis: max(40%, 5rem);
	}
	dt {
		color: var(--muted);
		font-size: 0.8125rem;
		overflow-wrap: anywhere;
	}
	dt::before {
		content: '';
		display: block;
		width: 1.5rem;
		height: 0.375rem;
		border-top: 3px solid var(--accent);
	}
	dt.other::before {
		border-top-style: dotted;
	}
	dt.world::before {
		border-top: 2px dashed var(--muted);
	}
	dt.theme::before {
		border-top: 1px solid var(--muted);
	}
	dd {
		margin: auto 0 0;
		white-space: nowrap;
		font-size: 1.125rem;
		font-weight: 600;
	}
	path {
		fill: none;
		stroke: var(--accent);
		stroke-width: 2.5;
		stroke-linejoin: round;
		stroke-linecap: round;
	}
	path.other {
		stroke-width: 3;
		stroke-dasharray: 0.1 6;
	}
	path.world {
		stroke: var(--muted);
		stroke-width: 1.75;
		stroke-linecap: butt;
		stroke-dasharray: 5 4;
	}
	path.theme {
		stroke: var(--muted);
		stroke-width: 1;
	}
	rect {
		fill: var(--fill-strong);
	}
</style>
