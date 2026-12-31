<script lang="ts">
	import { formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import type { FinanceMonth } from '#lib/server/overview/finance.js';

	/** `plan` says whether the page has the part where the owner decides. */
	let { report, plan }: { report: FinanceMonth; plan: boolean } = $props();
	const amounts = $derived(report.amounts);
	const some = (value: string) => (toNumber(value) ?? 0) > 0;
	const open = $derived([...report.missing.map((m) => m.text), ...report.problems, ...report.gaps]);
</script>

<section class="panel block" aria-labelledby="month-title">
	<div class="row tight">
		<h2 id="month-title">This month's money</h2>
		{#if amounts}<span class="tag">Estimate</span>{/if}
	</div>
	{#if amounts}
		<p>
			{formatEur(amounts.monthly_eur)} from your plan.
			{#if some(amounts.to_reserve_eur)}Of that, {formatEur(amounts.to_reserve_eur)} goes to the reserve first.{/if}
			{#if some(amounts.to_invest_eur)}By your own weights, {some(amounts.to_reserve_eur) ? 'the rest' : 'it'} splits like this:{/if}
		</p>
		{#if some(amounts.to_invest_eur)}
			<ul class="rows" role="list">
				{#each amounts.classes as row (row.name)}
					<li class="row">
						<div>
							<span class="name">{row.name}</span>
							<p class="muted small">{formatPct(row.actual_pct)} now, {formatPct(row.after_pct)} then, target {formatPct(row.target_pct)}</p>
						</div>
						<strong class="number">{formatEur(row.amount_eur)}</strong>
					</li>
				{/each}
			</ul>
			<p class="small">
				Distance from your target mix: {amounts.drift_before_pp ?? '–'}, then {amounts.drift_after_pp ?? '–'} percentage points.
				{#if some(amounts.fees_eur)}Fees {formatEur(amounts.fees_eur)}.{/if}
				{#if some(amounts.unspent_eur)}{formatEur(amounts.unspent_eur)} stays in cash, below your smallest order.{/if}
			</p>
		{/if}
		<p class="muted small">{report.model} {report.unchecked.join(' ')}</p>
	{:else}
		<p>{report.missing.length ? 'No amounts until you decide this:' : 'No amounts, because:'}</p>
		<ul class="open">
			{#each open as text, i (i)}<li>{text}</li>{/each}
		</ul>
		{#if plan && report.missing.length}<div><a class="button" href="#plan-title">Go to your plan</a></div>{/if}
	{/if}
</section>

<style>
	.name::first-letter {
		text-transform: uppercase;
	}
	.name {
		display: inline-block;
	}
	.open {
		padding-inline-start: 1.25rem;
		list-style: disc;
	}
</style>
