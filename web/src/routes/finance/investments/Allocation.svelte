<script lang="ts">
	import { formatDay, formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import type { FinanceSnapshot } from '#lib/server/overview/finance.js';
	import Bar from '#lib/ui/Bar.svelte';

	let { report, value, problem }: {
		report: NonNullable<FinanceSnapshot['allocation']>;
		value: number | null;
		problem: string;
	} = $props();
	const missing = $derived(toNumber(report.unmapped_pct));
	const cost = $derived(report.cost);
	const matches = $derived(!problem && value !== null && value === toNumber(report.securities_eur));
</script>

<section class="panel block" aria-labelledby="allocation-title">
	<div class="row">
		<h2 id="allocation-title">Portfolio mix</h2>
		<span class="small muted">Calculated {formatDay(report.as_of)}</span>
	</div>
	{#if !matches}
		<p>{problem || 'The allocation and portfolio totals differ.'} Refresh the broker and Finance snapshots on the Mac.</p>
	{:else}
		{#if missing && missing > 0}
			<p>{formatPct(report.unmapped_pct)} unclassified. Assign the missing asset classes on the Mac to compare the whole portfolio.</p>
		{:else if report.drift_pp !== null}
			<p>Distance from the target mix · <strong>{report.drift_pp} percentage points</strong></p>
		{:else}
			<p class="muted">A comparison needs a policy with weights and a class for each position.</p>
		{/if}
		{#if report.classes.length}
			<ul role="list">
				{#each report.classes as row (row.name)}
					<li class="block">
						<div class="row">
							<b>{row.name}</b>
							{#if report.drift_pp !== null && row.drift_pp !== null}
								<span class="small number">{Number(row.drift_pp) > 0 ? '+' : ''}{row.drift_pp} pp</span>
							{/if}
						</div>
						{#if row.actual_pct !== null}
							<div class="measure"><span>Held</span><Bar parts={[{ share: toNumber(row.actual_pct) ?? 0 }]} /><span>{formatPct(row.actual_pct)}</span></div>
						{/if}
						{#if row.target_pct !== null}
							<div class="measure"><span>Target</span><Bar parts={[{ share: toNumber(row.target_pct) ?? 0, tone: 'mid' }]} /><span>{formatPct(row.target_pct)}</span></div>
						{/if}
					</li>
				{/each}
			</ul>
		{/if}
		<p class="small">
			{#if cost.weighted_pct !== null}
				Annual running costs · {formatEur(cost.known_annual_eur)} ({formatPct(cost.weighted_pct)})
			{:else if cost.known_annual_eur !== null}
				Known annual costs · {formatEur(cost.known_annual_eur)} on {formatPct(cost.known_pct)} of securities. Total unknown.
			{:else}
				Running costs unknown. Add expense ratios on the Mac.
			{/if}
		</p>
	{/if}
</section>

<style>
	ul { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 17rem), 1fr)); gap: 1.25rem 2rem; }
	li.block { gap: 0.375rem; }
	.measure {
		display: grid;
		grid-template-columns: 3.75rem minmax(0, 1fr) 4rem;
		align-items: center;
		font-size: 0.875rem;
		font-variant-numeric: tabular-nums;
	}
	.measure span:last-child { text-align: end; }
</style>
