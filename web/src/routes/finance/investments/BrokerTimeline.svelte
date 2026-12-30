<script lang="ts">
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { timeline, total } from '#lib/life/returns.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';

	let { report }: { report: BrokerReturns } = $props();
	const estimate = $derived(report.estimates);
	const daily = $derived(report.daily);
	const days = $derived(timeline(report));
	let index = $derived(days.length - 1);
	const picked = $derived(days[index]);
	const euro = (value: number) => formatEur(value / 100);
	const description = $derived(picked ? [
		formatDay(picked.day), picked.estimated ? 'Reconstructed' : 'Snapshot', euro(total(picked))
	].join(' · ') : '');
	const monthEnds = $derived([...new Map(days.map((day) => [day.day.slice(0, 7), day])).values()].toReversed());
	const chart = $derived.by(() => {
		if (days.length < 2) return [];
		const first = Date.parse(days[0]!.day);
		const duration = Date.parse(days.at(-1)!.day) - first;
		const values = days.map(total);
		const low = Math.min(...values);
		const range = Math.max(1, Math.max(...values) - low);
		return days.map((p) => ({
			...p, x: (Date.parse(p.day) - first) / duration * 580 + 10,
			y: 154 - (total(p) - low) / range * 142
		}));
	});
</script>

{#if daily}
	<p class="small">
		{#if daily.state === 'saved'}
			Daily snapshot · {formatDay(daily.day)}
		{:else}
			{daily.stage === 'prices' ? 'Snapshot saved. Price history paused' : 'Daily snapshot paused'} · {formatDay(daily.day)}.
			{#if daily.state === 'login'}
				Run <code>sc login --local-read-only</code> on the Mac.
			{:else}
				Check <code>finance/finance broker-daily</code> on the Mac.
			{/if}
		{/if}
	</p>
{/if}
{#if chart.length && picked}
	<figure>
		<figcaption>
			<h3>Scalable securities and cash</h3>
			<p class="small">Solid dots show saved balances. Open circles show estimates. Blank periods have no valuation.</p>
		</figcaption>
		<svg viewBox="0 0 600 166" aria-hidden="true">
			<line x1="10" x2="590" y1="154" y2="154" stroke="var(--line)" />
			{#each chart as p, i (p.day)}
				{#if i === index}
					<line x1={p.x} x2={p.x} y1="4" y2="162" stroke="currentColor" />
				{/if}
				<circle cx={p.x} cy={p.y} r={i === index ? 7 : 3.5} stroke-width="2"
					stroke="var(--accent)" fill={p.estimated ? 'none' : 'var(--accent)'} />
			{/each}
		</svg>
		<div class="dates small muted"><span>{formatDay(days[0]!.day)}</span><span>{formatDay(days.at(-1)?.day)}</span></div>
		<label for="broker-date">Inspect a valuation</label>
		<input id="broker-date" type="range" min="0" max={days.length - 1} step="1" bind:value={index} aria-valuetext={description} />
		<p><strong>{description}</strong></p>
		<p class="small">Securities {euro(picked.securities)} · Cash {euro(picked.cash)}</p>
	</figure>
	<details>
		<summary>Latest available value per month</summary>
		<table>
			<caption>Scalable securities and cash in euros</caption>
			<thead><tr><th scope="col">Date</th><th scope="col">Source</th><th scope="col">Value</th></tr></thead>
			<tbody>
				{#each monthEnds as p (p.day)}
					<tr><th scope="row">{formatDay(p.day)}</th><td>{p.estimated ? 'Estimate' : 'Snapshot'}</td><td>{euro(total(p))}</td></tr>
				{/each}
			</tbody>
		</table>
	</details>
{/if}
{#if estimate}
	<p class="small muted">
		{estimate.values.length} reconstructed dates · EUR prices for {estimate.priced} of {estimate.instruments} securities.
		Estimates use booked units, cash and same-day closes. Only snapshots count toward measured gains and plan comparisons.
	</p>
	{#if estimate.missing_months.length}
		<details>
			<summary>Months without a complete valuation ({estimate.missing_months.length})</summary>
			<p class="small">{estimate.missing_months.map(formatMonth).join(' · ')}</p>
		</details>
	{/if}
{/if}

<style>
	figure { margin: 0; font-variant-numeric: tabular-nums; }
	svg, input { inline-size: 100%; display: block; }
	input { min-block-size: 2.75rem; accent-color: var(--accent); }
	.dates { display: flex; justify-content: space-between; margin-block-end: 0.75rem; }
	summary { cursor: pointer; padding-block: 0.85rem; }
	table { inline-size: 100%; font-size: 0.875rem; font-variant-numeric: tabular-nums; }
	th, td { padding-block: 0.5rem; text-align: start; border-block-end: 1px solid var(--line); }
	th:last-child, td:last-child { text-align: end; }
	code { overflow-wrap: anywhere; }
</style>
