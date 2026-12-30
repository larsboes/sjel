<script lang="ts">
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { observed } from '#lib/life/comparison.js';
	import { monthName } from '#lib/life/scenario.js';
	import type { ValueDay } from '#lib/server/finance/history.js';
	import type { SavedScenario } from '#lib/server/finance/scenarios.js';

	import type { BrokerReturns } from '#lib/server/overview/finance.js';
	import type { Planning } from '#lib/server/finance/planning.js';
	import { attribution, brokerHistory, plannedFunding } from '#lib/life/returns.js';

	let { scenario, history, plan, report }: {
		scenario: SavedScenario; history: ValueDay[]; plan: Planning; report: BrokerReturns | null;
	} = $props();
	let manual = $state(false);
	const currentScope = $derived(plan.scope);
	const points = $derived(report?.points ?? []);
	const readings = $derived(scenario.broker?.tracked ? brokerHistory(points, plan.brokerScope, report?.rejected_days) : history);
	const covered = $derived(scenario.broker?.tracked ? plan.brokerScope : plan.securitiesScope);
	const scope = $derived(scenario.broker?.scope ?? (manual ? currentScope : null));
	const rows = $derived(scope ? observed(scenario, readings, scope, plan.today) : []);
	const latest = $derived(rows.findLast((r) => r.actual !== null));
	const peak = $derived(Math.max(1, ...rows.map((r) => Math.max(r.expected, r.actual ?? 0))));
	const money = (value: number, signed = false) => formatEur(value / 100, signed);
</script>

<details>
	<summary>Portfolio vs plan{#if latest?.difference != null} · {money(latest.difference, true)} on {formatDay(latest.day)}{/if}</summary>
	{#if !scenario.broker}
		{#if currentScope}
			<label><input type="checkbox" bind:checked={manual} /> Compare this manual start with today's securities accounts</label>
		{:else}
			<p>This manual plan has no linked accounts. Refresh Finance to choose a comparison.</p>
		{/if}
	{/if}
	{#if scope}
		<p class="small">Each month shows the latest broker reading after the save date against the month-end plan. The difference includes funding and timing. Investment gain uses the change in securities and broker cash after transfers.</p>
		{#if !scenario.broker || scope !== covered}
			<p class="small muted">To separate funding and performance, save a plan using Scalable securities and broker cash.</p>
		{/if}
		{#if !latest}<p class="muted small">Waiting for a later reading with the same accounts and complete dates.</p>{/if}
		<ol role="list">
			{#each rows.toReversed() as row (row.month)}
				<li>
					<strong>{formatMonth(monthName(row.month))}</strong>
					<p class="small">Plan · {money(row.expected)}</p>
					<div aria-hidden="true" style:width={row.expected / peak * 100 + '%'}></div>
					{#if row.actual !== null && row.difference !== null}
						{const result = $derived(attribution(scenario, points, covered, row.day, row.actual))}
						<p class="small">Actual · {money(row.actual)} on {formatDay(row.day)}</p>
						<div class="actual" aria-hidden="true" style:width={row.actual / peak * 100 + '%'}></div>
						<b>{money(row.difference, true)} vs plan</b>
						{#if result && result.gain !== null && scenario.broker}
							{const planned = $derived(plannedFunding(scenario, row.month))}
							{const growth = $derived(row.expected - Math.round(scenario.initial * 100) - planned)}
							<p class="small">Since {formatDay(scenario.broker.day)} · Deposits {money(result.deposits)} · Withdrawals {money(result.withdrawals)}
								{#if result.overnight} · Overnight transfers {money(result.overnight, true)}{/if}
							</p>
							<p class="small">Net funding {money(result.net, true)} · Planned {money(planned, true)}</p>
							<p class="small">Investment gain {money(result.gain, true)} · Planned growth {money(growth, true)}
								{#if !scenario.broker.tracked} · Less change in broker cash {money(result.cashChange, true)}{/if}
							</p>
						{:else if scenario.broker && scope === covered}
							<p class="small muted">The two readings lack matching balances or continuous transaction history.</p>
						{/if}
					{:else}
						<p class="small muted">{row.issue}{row.day ? ' · ' + formatDay(row.day) : ''}</p>
					{/if}
				</li>
			{/each}
		</ol>
	{/if}
</details>

<style>
	summary, label { cursor: pointer; display: block; padding-block: 0.75rem; }
	summary { display: list-item; }
	ol { padding: 0; list-style: none; }
	li { display: grid; gap: 0.4rem; border-block-start: 1px solid var(--line); padding-block: 0.75rem; font-variant-numeric: tabular-nums; }
	div { block-size: 0.4rem; border-radius: 0.3rem; background: var(--muted); }
	.actual { background: var(--accent); }
</style>
