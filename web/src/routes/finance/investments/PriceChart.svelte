<script lang="ts">
	import { formatDay, formatEur, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import type { GuidePosition } from '#lib/server/overview/finance.js';

	let { position }: { position: GuidePosition } = $props();
	let showsAll = $state(false);

	const W = 640;
	const H = 200;
	const PAD_L = 56;
	const PAD_R = 12;
	const PAD_T = 16;
	const PAD_B = 24;

	const candles = $derived(showsAll ? position.chart.months : position.chart.weeks);
	const chart = $derived.by(() => {
		if (!candles.length) return null;
		const closes = candles.map((c) => toNumber(c.close_eur) ?? 0);
		const avgs = showsAll ? [] : candles.map((c) => toNumber(c.average_eur)).filter((v): v is number => v != null);
		const stepPrices = position.steps
			.filter((s) => s.state !== 'done')
			.map((s) => toNumber(s.price_eur))
			.filter((v): v is number => v != null);
		const ko = toNumber(position.chart.knock_out_eur);
		const allVals = [...closes, ...avgs, ...stepPrices, ...(ko != null ? [ko] : [])];
		const rawMin = Math.min(...allVals);
		const rawMax = Math.max(...allVals);
		const span = Math.max(1, rawMax - rawMin);
		const minY = rawMin - span * 0.08;
		const maxY = rawMax + span * 0.08;

		const xOf = (i: number) => PAD_L + (candles.length === 1 ? (W - PAD_L - PAD_R) / 2 : (i / (candles.length - 1)) * (W - PAD_L - PAD_R));
		const yOf = (v: number) => PAD_T + (1 - (v - minY) / (maxY - minY)) * (H - PAD_T - PAD_B);

		const pricePath = closes.map((v, i) => `${i === 0 ? 'M' : 'L'}${xOf(i).toFixed(1)},${yOf(v).toFixed(1)}`).join(' ');
		const avgPoints = showsAll
			? []
			: candles
					.map((c, i) => {
						const avg = toNumber(c.average_eur);
						return avg == null ? null : `${xOf(i).toFixed(1)},${yOf(avg).toFixed(1)}`;
					})
					.filter((p): p is string => p != null);
		const avgPath = avgPoints.length > 1 ? `M${avgPoints.join(' L')}` : '';

		const levels = [
			...position.steps
				.filter((s) => s.state !== 'done')
				.map((s) => {
					const val = toNumber(s.price_eur);
					return val == null ? null : { y: yOf(val), label: `${s.when === 'above' ? '↑' : '↓'} ${formatWholeEur(val)}`, kind: 'step' as const };
				})
				.filter((l): l is { y: number; label: string; kind: 'step' } => l != null),
			...(ko != null ? [{ y: yOf(ko), label: `KO ${formatWholeEur(ko)}`, kind: 'ko' as const }] : [])
		];

		const firstDate = candles[0]!.start;
		const trades = position.trades
			.filter((t) => t.date >= firstDate)
			.map((t) => {
				const idx = candles.findIndex((c) => c.start >= t.date);
				const i = idx === -1 ? candles.length - 1 : idx;
				const price = position.certificate ? (toNumber(candles[i]!.close_eur) ?? 0) : (toNumber(t.price_eur) ?? 0);
				return {
					x: xOf(i),
					y: yOf(price),
					side: t.side,
					label: `${t.side === 'buy' ? 'Bought' : 'Sold'} ${t.quantity} on ${formatDay(t.date)}`
				};
			});

		return { minY, maxY, pricePath, avgPath, levels, trades, firstDate, lastDate: candles[candles.length - 1]!.start };
	});
</script>

<div class="chart-wrap">
	<div class="row">
		<span class="small"><strong>{position.chart.name}</strong> {formatEur(position.chart.price_eur)}</span>
		<div class="segments" role="group" aria-label="Price range">
			<label>
				<input type="radio" name="range-{position.isin}" checked={!showsAll} onchange={() => (showsAll = false)} />
				1 year
			</label>
			<label>
				<input type="radio" name="range-{position.isin}" checked={showsAll} onchange={() => (showsAll = true)} />
				Since buying
			</label>
		</div>
	</div>
	{#if chart}
		<svg viewBox="0 0 {W} {H}" role="img" aria-label="Price chart for {position.chart.name}" class="price-svg">
			<line x1={PAD_L} y1={PAD_T} x2={W - PAD_R} y2={PAD_T} class="grid-line" />
			<line x1={PAD_L} y1={H - PAD_B} x2={W - PAD_R} y2={H - PAD_B} class="grid-line" />
			<text x={PAD_L - 6} y={PAD_T + 4} text-anchor="end" class="axis-text">{formatWholeEur(chart.maxY)}</text>
			<text x={PAD_L - 6} y={H - PAD_B} text-anchor="end" class="axis-text">{formatWholeEur(chart.minY)}</text>
			<text x={PAD_L} y={H - 6} text-anchor="start" class="axis-text">{chart.firstDate.slice(0, 7)}</text>
			<text x={W - PAD_R} y={H - 6} text-anchor="end" class="axis-text">{chart.lastDate.slice(0, 7)}</text>

			{#each chart.levels as lvl, i (i)}
				<line x1={PAD_L} y1={lvl.y} x2={W - PAD_R} y2={lvl.y} class={['level-line', lvl.kind]} />
				<text x={W - PAD_R} y={Math.max(PAD_T + 10, lvl.y - 4)} text-anchor="end" class={['level-text', lvl.kind]}>{lvl.label}</text>
			{/each}

			{#if chart.avgPath}
				<path d={chart.avgPath} class="avg-line" />
			{/if}
			<path d={chart.pricePath} class="price-line" />

			{#each chart.trades as t, i (i)}
				<circle cx={t.x} cy={t.y} r="4" class={['trade-dot', t.side]}>
					<title>{t.label}</title>
				</circle>
			{/each}
		</svg>
		{#if position.chart.below_high_pct}
			<p class="muted small">
				{position.chart.below_high_pct}% below 12-month high of {formatEur(position.chart.high_eur)}. Low {formatEur(position.chart.low_eur)}.
			</p>
		{/if}
	{:else}
		<p class="muted small">No prices yet.</p>
	{/if}
</div>

<style>
	.segments {
		flex-wrap: wrap;
	}
	.chart-wrap {
		grid-template-columns: minmax(0, 1fr);
		display: grid;
		gap: 0.5rem;
	}
	.price-svg {
		width: 100%;
		height: auto;
		display: block;
		overflow: visible;
	}
	.grid-line {
		stroke: var(--line);
		stroke-width: 1;
	}
	.axis-text {
		fill: var(--muted);
		font-size: 11px;
		font-variant-numeric: tabular-nums;
	}
	.price-line {
		fill: none;
		stroke: var(--accent);
		stroke-width: 2;
		stroke-linejoin: round;
		stroke-linecap: round;
	}
	.avg-line {
		fill: none;
		stroke: var(--muted);
		stroke-width: 1.5;
		stroke-dasharray: 4 3;
	}
	.level-line {
		stroke-width: 1.25;
		stroke-dasharray: 5 4;
	}
	.level-line.step {
		stroke: var(--warn);
	}
	.level-line.ko {
		stroke: var(--danger);
	}
	.level-text {
		font-size: 11px;
		font-variant-numeric: tabular-nums;
	}
	.level-text.step {
		fill: var(--warn);
	}
	.level-text.ko {
		fill: var(--danger);
	}
	.trade-dot.buy {
		fill: var(--accent);
		stroke: var(--surface);
		stroke-width: 1.5;
	}
	.trade-dot.sell {
		fill: var(--warn);
		stroke: var(--surface);
		stroke-width: 1.5;
	}
</style>
