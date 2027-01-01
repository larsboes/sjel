<script lang="ts">
	import { formatDay, formatEur, formatMonth, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import type { GuidePosition } from '#lib/server/overview/finance.js';
	import Plot, { type Scale } from './Plot.svelte';

	let { position }: { position: GuidePosition } = $props();
	/** One range can be empty while the other one has prices. */
	let showsAll = $derived(!position.chart.weeks.length && position.chart.months.length > 0);

	const candles = $derived(
		(showsAll ? position.chart.months : position.chart.weeks).map((c) => ({
			day: c.start, at: Date.parse(c.start), close: toNumber(c.close_eur) ?? 0, average: showsAll ? null : toNumber(c.average_eur)
		}))
	);
	const at = $derived(candles.map((c) => c.at));
	let index = $derived(candles.length - 1);
	const picked = $derived(candles[index]);
	/** The prices at which the owner wanted to look again, and the one that ends a certificate. */
	const levels = $derived.by(() => {
		const knockOut = toNumber(position.chart.knock_out_eur);
		return [
			...position.steps.filter((s) => s.state !== 'done').flatMap((s) => {
				const price = toNumber(s.price_eur);
				return price === null ? [] : [{ price, label: `${s.when === 'above' ? '↑' : '↓'} ${formatWholeEur(price)}`, kind: 'step' }];
			}),
			...(knockOut === null ? [] : [{ price: knockOut, label: `Knock-out ${formatWholeEur(knockOut)}`, kind: 'out' }])
		].sort((a, b) => b.price - a.price);
	});
	/** Where each label stands: above its line, and never on the label before it. */
	function labelled({ y, top }: Scale) {
		let last = top - 4;
		return levels.map((level) => ({ ...level, line: y(level.price), text: (last = Math.max(last + 14, y(level.price) - 4)) }));
	}
	const trades = $derived(
		candles.length
			? position.trades.filter((t) => t.date >= candles[0]!.day).map((t) => {
					const later = candles.find((c) => c.day >= t.date) ?? candles.at(-1)!;
					return {
						at: later.at,
						price: position.certificate ? later.close : (toNumber(t.price_eur) ?? 0),
						side: t.side,
						label: `${t.side === 'buy' ? 'Bought' : 'Sold'} ${t.quantity} on ${formatDay(t.date)}`
					};
				})
			: []
	);
	const values = $derived([...candles.flatMap((c) => (c.average === null ? [c.close] : [c.close, c.average])), ...levels.map((l) => l.price), ...trades.map((t) => t.price)]);
	const when = (day: string) => (showsAll ? formatMonth(day) : `Week of ${formatDay(day)}`);

	function path({ x, y }: Scale, pick: (c: (typeof candles)[number]) => number | null) {
		const points = candles.flatMap((c) => {
			const v = pick(c);
			return v === null ? [] : [`${x(c.at).toFixed(1)},${y(v).toFixed(1)}`];
		});
		return points.length > 1 ? `M${points.join('L')}` : '';
	}
</script>

<div class="block">
	<p class="small"><strong>{position.chart.name}</strong> {formatEur(position.chart.price_eur)}</p>
	{#if picked}
		<p class="facts">
			<span class="close">{when(picked.day)}, close <strong>{formatEur(picked.close)}</strong></span>
			{#if picked.average !== null}<span class="average">Average of {position.chart.average_weeks} weeks <strong>{formatEur(picked.average)}</strong></span>{/if}
		</p>
		<Plot bind:index {at} low={Math.min(...values)} high={Math.max(...values)} value={picked.close} tall
			label="Week in the price chart of {position.chart.name}" says={`${when(picked.day)} · ${formatEur(picked.close)}`}>
			{#snippet children(scale)}
				{#each labelled(scale) as level, i (i)}
					<line x1="0" x2={scale.right} y1={level.line} y2={level.line} class={level.kind} />
					<text x="2" y={level.text}>{level.label}</text>
				{/each}
				<path d={path(scale, (c) => c.average)} class="average" />
				<path d={path(scale, (c) => c.close)} />
				{#each trades as t, i (i)}
					<circle cx={scale.x(t.at)} cy={scale.y(t.price)} r="5" class={t.side}><title>{t.label}</title></circle>
				{/each}
			{/snippet}
		</Plot>
	{:else}
		<p class="muted small">{position.chart.weeks.length || position.chart.months.length ? 'No prices in this range yet.' : 'No prices yet.'}</p>
	{/if}
	{#if position.chart.weeks.length || position.chart.months.length}
		<div>
			<div class="segments" role="group" aria-label="Price range">
				<label><input type="radio" name="range-{position.isin}" checked={!showsAll} onchange={() => (showsAll = false)} />1 year</label>
				<label><input type="radio" name="range-{position.isin}" checked={showsAll} onchange={() => (showsAll = true)} />Since buying</label>
			</div>
		</div>
	{/if}
	{#if picked}
		{#if trades.length}
			<details>
				<summary class="small">Bought and sold <span class="muted number">{trades.length}</span></summary>
				<ul class="small" role="list">{#each trades as t, i (i)}<li>{t.label}</li>{/each}</ul>
			</details>
		{/if}
		{#if position.chart.below_high_pct}
			<p class="muted small">
				{position.chart.below_high_pct}% below 12-month high of {formatEur(position.chart.high_eur)}. Low {formatEur(position.chart.low_eur)}.
			</p>
		{/if}
	{/if}
</div>

<style>
	.facts {
		gap: 0.25rem 1rem;
	}
	summary {
		min-height: var(--target);
		align-content: center;
		cursor: pointer;
	}
	strong {
		color: var(--text);
	}
	.facts span::before {
		content: '';
		display: inline-block;
		width: 0.875rem;
		margin-right: 0.375rem;
		border-top: 2px solid var(--accent);
		vertical-align: middle;
	}
	.facts .average::before {
		border-top: 2px dashed var(--muted);
	}
	path {
		fill: none;
		stroke: var(--accent);
		stroke-width: 2;
		stroke-linejoin: round;
		stroke-linecap: round;
	}
	path.average {
		stroke: var(--muted);
		stroke-width: 1.5;
		stroke-dasharray: 4 3;
	}
	line {
		stroke: var(--warn);
		stroke-width: 1.5;
		stroke-dasharray: 6 4;
	}
	line.out {
		stroke: var(--danger);
	}
	text {
		fill: var(--text);
		font-size: 12px;
		font-variant-numeric: tabular-nums;
	}
	circle {
		fill: var(--accent);
		stroke: var(--surface);
		stroke-width: 2;
	}
	circle.sell {
		fill: var(--warn);
	}
</style>
