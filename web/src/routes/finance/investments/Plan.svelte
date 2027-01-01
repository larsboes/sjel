<script lang="ts">
	import { formatDay, formatEur, formatPct, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import type { FinancePolicy, FinanceRisk } from '#lib/server/overview/finance.js';

	let { decided, risk }: { decided: NonNullable<FinancePolicy['decided']>; risk: FinanceRisk | null } = $props();
	const loss = $derived(toNumber(decided.tolerable_loss_eur));
</script>

<ul class="lines" role="list">
	<li class="row">
		<span>Loss you accept</span>
		<strong class="number">{formatEur(decided.tolerable_loss_eur)}</strong>
	</li>
	{#each risk?.crashes ?? [] as c (c.fall_pct)}
		<li class="row">
			<span class="muted">If everything falls {formatPct(c.fall_pct)}</span>
			<span class="facts number">
				{#if loss !== null && (toNumber(c.loss_eur) ?? 0) > loss}<span class="tag danger">Over your limit</span>{/if}
				<span>−{formatWholeEur(c.loss_eur)}</span>
			</span>
		</li>
	{/each}
	{#each decided.goals as goal, i (i)}
		<li class="row">
			<span>{goal.name}</span>
			<span class="facts number">
				{#if goal.amount_eur}<strong>{formatWholeEur(goal.amount_eur)}</strong>{/if}
				<span>{formatDay(goal.needed_by)}</span>
			</span>
		</li>
	{/each}
	<li class="row">
		<span>Each month, after a reserve of {formatWholeEur(decided.reserve_eur)}</span>
		<strong class="number">{formatWholeEur(decided.monthly_eur)}</strong>
	</li>
	<li class="row">
		<span>Target</span>
		<span class="number">{decided.targets.map((t) => `${t.name} ${formatPct(t.weight_pct)}`).join(' · ')}</span>
	</li>
</ul>
<p class="muted small">The falls are a simple model, not a forecast.</p>

<style>
	.lines {
		display: grid;
		gap: 0.625rem;
	}
</style>
