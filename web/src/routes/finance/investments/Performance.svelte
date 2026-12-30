<script lang="ts">
	import BrokerTimeline from './BrokerTimeline.svelte';
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { funding, period, sumActivity, total, type Activity } from '#lib/life/returns.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';

	let { report }: { report: BrokerReturns } = $props();
	const points = $derived(report.points);
	let to = $derived(points.length - 1);
	let from = $derived(to > 0 ? to - 1 : -1);
	const end = $derived(points[to]);
	const start = $derived(points[from]);
	const result = $derived(period(points, from, to));
	const money = (cents: number, signed = false) => formatEur(cents / 100, signed);
</script>

{#snippet activity(row: Activity)}
	<dl class="small">
		<div><dt>Deposits</dt><dd>{money(row.deposits)}</dd></div>
		<div><dt>Withdrawals</dt><dd>{money(row.withdrawals)}</dd></div>
		<div><dt>Net funding</dt><dd>{money(funding(row), true)}</dd></div>
		{#if row.moved_in || row.moved_out}
			<div><dt>Internal in</dt><dd>{money(row.moved_in)}</dd></div>
			<div><dt>Internal out</dt><dd>{money(row.moved_out)}</dd></div>
		{/if}
		<div><dt>Dividends</dt><dd>{money(row.dividends, true)}</dd></div>
		<div><dt>Interest</dt><dd>{money(row.interest, true)}</dd></div>
		<div><dt>Fees</dt><dd>{money(row.fees, true)}</dd></div>
		<div><dt>Taxes</dt><dd>{money(row.taxes, true)}</dd></div>
		<div><dt>Trade cash</dt><dd>{money(row.trades, true)}</dd></div>
		<div><dt>Other cash</dt><dd>{money(row.other, true)}</dd></div>
	</dl>
{/snippet}

<section class="panel block" aria-labelledby="performance-title">
	<h2 id="performance-title">Funding and performance</h2>
	<BrokerTimeline {report} />
	{#if report.rejected_days.length}
		<p class="small">Skipped {report.rejected_days.length} broker readings, most recently {formatDay(report.rejected_days.at(-1))}. Check the export, cash, positions and pending orders on the Mac.</p>
	{/if}
	{#if end}
		<p>Scalable · Securities and broker cash · {formatDay(end.day)}</p>
		{#if !report.ready}<p class="small muted">Historical figures only. Refresh the broker export before starting a linked plan.</p>{/if}
		{#if points.length > 1}
			<div class="dates">
				<label>From
					<select class="input" bind:value={from}>
						<option value={-1}>First booking</option>
						{#each points.slice(0, to) as p, i (p.day)}
							<option value={i}>{formatDay(p.day)}</option>
						{/each}
					</select>
				</label>
				<label>Through
					<select class="input" bind:value={to}>
						{#each points as p, i (p.day)}
							<option value={i}>{formatDay(p.day)}</option>
						{/each}
					</select>
				</label>
			</div>
		{:else}
			<p class="small muted">One valuation. The next reconciled export enables a comparison between dates.</p>
		{/if}
		{#if result}
			<dl class="headline">
				<div><dt>Deposits</dt><dd>{money(result.deposits)}</dd></div>
				<div><dt>Withdrawals</dt><dd>{money(result.withdrawals)}</dd></div>
				<div><dt>Overnight transfers</dt><dd>{money(result.overnight, true)}</dd></div>
				<div><dt>{start ? 'Investment gain' : 'Estimated gain'}</dt>
					<dd>{result.gain === null ? 'Unavailable' : money(result.gain, true)}</dd></div>
			</dl>
			{#if !start}
				<p class="small muted">Assumes a zero balance before {formatDay(end.since)}.
					Assumes same-day swaps stay within the account.
					{#if end.pairs}Treats {end.pairs} matched securities transfers between custodians as internal.{/if}
					{#if end.unresolved}Unpriced securities movements prevent a gain estimate.{/if}
				</p>
			{/if}
			{#if result.gain !== null}
				<p class="small">Balance change {money(result.change, true)} less net funding {money(result.net, true)}.</p>
				<dl class="small">
					<div><dt>Trading and price changes</dt><dd>{money(result.gain - result.dividends - result.interest - result.fees - result.taxes, true)}</dd></div>
					<div><dt>Dividends</dt><dd>{money(result.dividends, true)}</dd></div>
					<div><dt>Interest</dt><dd>{money(result.interest, true)}</dd></div>
					<div><dt>Fees</dt><dd>{money(result.fees, true)}</dd></div>
					<div><dt>Taxes</dt><dd>{money(result.taxes, true)}</dd></div>
				</dl>
			{/if}
		{:else}
			<p>History changed or securities moved between these dates. Choose a later starting balance.</p>
		{/if}
		<p class="small muted">Closing balance {money(total(end))} · Securities {money(end.securities)} · Cash {money(end.cash)}. Overnight savings are separate.</p>
	{:else}
		<p>No reconciled broker valuation. Cash activity alone cannot establish performance.</p>
	{/if}
	<h3>Recorded cash activity</h3>
	<p class="small muted">Each account stands alone. Transfers between accounts appear on both sides. Only recorded months appear. Purchases and sales move cash within it. Fees and taxes show separate bookings only. Charges included in trades or distributions stay there.</p>
	{#each report.books as book (book.source)}
		<details>
			<summary>{book.source} · {book.months.at(0)?.month} – {book.months.at(-1)?.month}</summary>
			<p class="small muted">{book.source === 'Scalable broker' ? 'Reversals reduce the original category.' : 'Ledger categories only. Other cash can include everyday spending. Transfers use the booked direction.'}</p>
			{@render activity(sumActivity(book.months))}
			{#each [...new Set(book.months.map((row) => row.month.slice(0, 4)))].toReversed() as year (year)}
				{const months = $derived(book.months.filter((m) => m.month.startsWith(year)))}
				<details>
					<summary>{year} · Net funding {money(funding(sumActivity(months)), true)}</summary>
					{@render activity(sumActivity(months))}
					{#each months.toReversed() as month (month.month)}
						<details>
							<summary>{formatMonth(month.month)} · {money(funding(month), true)}</summary>
							{@render activity(month)}
						</details>
					{/each}
				</details>
			{/each}
		</details>
	{:else}
		<p class="small muted">No broker bookings available.</p>
	{/each}
</section>

<style>
	dl, .dates { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(10rem, 100%), 1fr)); gap: 0.85rem; margin-block: 0.75rem; }
	dt { color: var(--muted); font-size: 0.85rem; }
	dd { margin: 0; font-variant-numeric: tabular-nums; overflow-wrap: anywhere; }
	.headline dd { font-size: 1.15rem; font-weight: 600; }
	label { display: grid; gap: 0.25rem; }
	details { border-block-start: 1px solid var(--line); }
	details details { margin-inline-start: 0.75rem; }
	summary { padding-block: 0.8rem; cursor: pointer; font-variant-numeric: tabular-nums; }
</style>
