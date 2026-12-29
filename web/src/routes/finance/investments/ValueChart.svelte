<script lang="ts">
	import { formatDay, formatEur, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import type { ValueDay } from '#lib/server/finance/history.js';

	let { history, missing }: { history: ValueDay[]; missing: string[] } = $props();

	const DAY = 86_400_000;
	const RANGES = [
		{ name: '6 months', days: 183 },
		{ name: '1 year', days: 366 },
		{ name: 'All', days: Infinity }
	];
	const W = 640;
	const H = 200;

	const all = $derived(
		history.map((d) => ({
			day: d.day,
			at: Date.parse(d.day),
			value: toNumber(d.value_eur) ?? 0,
			cost: toNumber(d.cost_eur),
			accounts: d.accounts
		}))
	);
	type Point = (typeof all)[number];
	const last = $derived(all.at(-1));
	const span = $derived(last ? (last.at - all[0]!.at) / DAY : 0);
	/** A range shows only when it leaves something out. */
	const ranges = $derived(RANGES.filter((r, i) => i === RANGES.length - 1 || span > r.days));
	let picked = $state('All');
	const days = $derived(ranges.find((r) => r.name === picked)?.days ?? Infinity);
	const points = $derived(last ? all.filter((p) => last.at - p.at <= days * DAY) : []);
	const gain = $derived(last && last.cost !== null ? last.value - last.cost : null);
	/** True when a depot joined or left, which moves the line without any change in price. */
	const mixed = $derived(points.some((p) => p.accounts !== points[0]!.accounts));

	const chart = $derived.by(() => {
		if (points.length < 2) return null;
		const values = points.flatMap((p) => (p.cost === null ? [p.value] : [p.value, p.cost]));
		const low = Math.min(...values);
		const high = Math.max(...values);
		const room = Math.max(1, high - low) * 0.08;
		const [from, to] = [points[0]!.at, points.at(-1)!.at];
		const x = (at: number) => ((at - from) / (to - from)) * W;
		const y = (v: number) => (1 - (v - low + room) / (high - low + 2 * room)) * H;
		/** The line stops where the set of depots changes or a figure is missing. */
		const path = (pick: (p: Point) => number | null) => {
			let line = '';
			let before: Point | undefined;
			for (const p of points) {
				const v = pick(p);
				if (v !== null) line += `${before?.accounts === p.accounts ? 'L' : 'M'}${x(p.at).toFixed(1)},${y(v).toFixed(1)}`;
				before = v === null ? undefined : p;
			}
			return line;
		};
		return { low, high, lowY: y(low), highY: y(high), value: path((p) => p.value), cost: path((p) => p.cost) };
	});
</script>

{#if last}
	<section class="panel block" aria-labelledby="history-title">
		<div class="row">
			<h2 id="history-title">How it develops</h2>
			{#if chart && ranges.length > 1}
				<div class="segments" role="group" aria-label="Time range">
					{#each ranges as r (r.name)}
						<label><input type="radio" name="value-range" value={r.name} bind:group={picked} />{r.name}</label>
					{/each}
				</div>
			{/if}
		</div>
		<p class="facts number">
			<span class="mark">Value <strong>{formatEur(last.value)}</strong></span>
			<span class="mark dashed">Paid for it <strong>{last.cost === null ? 'Unknown' : formatEur(last.cost)}</strong></span>
			{#if gain !== null}<span>Difference <strong>{formatEur(gain, true)}</strong></span>{/if}
		</p>
		{#if chart}
			<p class="scale">{formatWholeEur(chart.high)}</p>
			<svg viewBox="0 0 {W} {H}" preserveAspectRatio="none" role="img" aria-label="Value from {formatDay(points[0]!.day)} to {formatDay(last.day)}: {formatEur(points[0]!.value)} to {formatEur(last.value)}">
				<line x2={W} y1={chart.highY} y2={chart.highY} class="grid" />
				<line x2={W} y1={chart.lowY} y2={chart.lowY} class="grid" />
				<path d={chart.cost} class="cost" />
				<path d={chart.value} class="value" />
			</svg>
			<p class="scale">{formatWholeEur(chart.low)}</p>
			<p class="scale ends"><span>{formatDay(points[0]!.day)}</span><span>{formatDay(last.day)}</span></p>
		{/if}
		<p class="muted small">
			{#if !chart}The line starts with the next broker day after {formatDay(last.day)}.{/if}
			{#if mixed}The line breaks where a depot was added or removed.{/if}
			{#if missing.length}Not counted: {missing.join(', ')}.{/if}
			Without dividends and sold units. Past values say nothing about the next ones.
		</p>
	</section>
{/if}

<style>
	.facts {
		flex-wrap: wrap;
		justify-content: flex-start;
		gap: 0.25rem 1.25rem;
		margin: 0;
		white-space: normal;
	}
	.mark::before {
		content: '';
		display: inline-block;
		width: 0.875rem;
		margin-right: 0.375rem;
		border-top: 2px solid var(--accent);
		vertical-align: middle;
	}
	.dashed::before {
		border-top: 2px dashed var(--muted);
	}
	svg {
		display: block;
		width: 100%;
		height: clamp(8rem, 24vw, 13rem);
	}
	/* Text outside the drawing keeps its size on every screen. */
	.scale {
		margin: 0;
		color: var(--muted);
		font-size: 0.8125rem;
		line-height: 1.2;
		font-variant-numeric: tabular-nums;
	}
	.ends {
		display: flex;
		justify-content: space-between;
	}
	line,
	path {
		vector-effect: non-scaling-stroke;
	}
	.grid {
		stroke: var(--line);
	}
	path {
		fill: none;
		stroke-linejoin: round;
		stroke-linecap: round;
	}
	.value {
		stroke: var(--accent);
		stroke-width: 2;
	}
	.cost {
		stroke: var(--muted);
		stroke-width: 1.5;
		stroke-dasharray: 5 4;
	}
</style>
