<script lang="ts">
	import { formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import type { FinanceSnapshot } from '#lib/server/overview/finance.js';
	import PlanPath from './PlanPath.svelte';

	let { finance, custodians }: { finance: FinanceSnapshot; custodians: string[] } = $props();
	const report = $derived(finance.month);
	const amounts = $derived(report?.amounts ?? null);
	const some = (value: string) => (toNumber(value) ?? 0) > 0;
	const decided = $derived(finance.policy?.decided ?? null);
	/** What is missing in the data. Without a plan the path below says what to decide. */
	const open = $derived([...(finance.policy ? [] : (report?.missing ?? []).map((m) => m.text)), ...(decided || !finance.policy ? (report?.problems ?? []) : []), ...(report?.gaps ?? [])]);
	/** Only beside an amount. Alone it would read as one. The overview shows it always. */
	const free = $derived(finance.guide?.money?.free_eur);
</script>

<section class="panel block" aria-labelledby="month-title">
	<div class="row tight">
		<h2 id="month-title">This month's money</h2>
		{#if amounts}<span class="tag">Estimate</span>{/if}
	</div>
	{#if report && amounts}
		<p>
			{formatEur(amounts.monthly_eur)} from your plan.
			{#if some(amounts.to_reserve_eur)}Of that, {formatEur(amounts.to_reserve_eur)} goes to the reserve first.{/if}
			{#if some(amounts.to_invest_eur)}By your own weights, {some(amounts.to_reserve_eur) ? 'the rest' : 'it'} splits like this:{/if}
		</p>
		{#if some(amounts.to_invest_eur)}
			<ul class="rows" role="list">
				{#each amounts.classes as row (row.name)}
					<li class="row tight">
						<div>
							<span class="name class">{row.name}</span>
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
	{:else if open.length}
		<p>{report?.missing.length ? 'No amounts until you decide this:' : 'No amounts, because:'}</p>
		<ul class="open">
			{#each open as text, i (i)}<li>{text}</li>{/each}
		</ul>
	{/if}
	<PlanPath {finance} {custodians} />
	{#if amounts && free}
		<p class="row tight free">
			<span class="muted small">Free to invest after reserve and card bills</span>
			<strong class="number">{formatEur(free)}</strong>
		</p>
	{/if}
</section>

<style>
	.class {
		display: inline-block;
	}
	.class::first-letter {
		text-transform: uppercase;
	}
	.open {
		padding-inline-start: 1.25rem;
		list-style: disc;
	}
	.free {
		margin-top: 0.25rem;
		padding-top: 0.75rem;
		border-top: 1px solid var(--line);
	}
	.free > :first-child {
		flex-basis: 12rem;
	}
</style>
