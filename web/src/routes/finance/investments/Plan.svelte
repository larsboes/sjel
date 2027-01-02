<script lang="ts">
	import { formatDay, formatEur, formatPct, formatWholeEur } from '#lib/finance-format.js';
	import type { FinancePolicy } from '#lib/server/overview/finance.js';

	let { decided }: { decided: NonNullable<FinancePolicy['decided']> } = $props();
</script>

<ul class="lines" role="list">
	<li class="row">
		<span>Loss you accept</span>
		<strong class="number">{formatEur(decided.tolerable_loss_eur)}</strong>
	</li>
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

<style>
	.lines {
		display: grid;
		gap: 0.625rem;
	}
</style>
