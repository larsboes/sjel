<script lang="ts">
	import { formatDay, formatEur, formatPct, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import type { FinancePolicy, FinanceRisk } from '#lib/server/overview/finance.js';
	import PlanSetup from './PlanSetup.svelte';

	let {
		policy,
		risk,
		custodians,
		reserve
	}: { policy: FinancePolicy; risk: FinanceRisk | null; custodians: string[]; reserve: number | null } = $props();

	const decided = $derived(policy.decided);
	const loss = $derived(toNumber(decided?.tolerable_loss_eur));
	/** A file with an error in it is not the same as decisions that are still open. */
	const wrong = $derived(policy.blockers.some((b) => !b.startsWith('Missing')));
</script>

<section class="panel block" aria-labelledby="plan-title">
	<div class="row">
		<h2 id="plan-title">Your plan</h2>
		{#if decided}<span class="muted small">Review by {formatDay(decided.review_by)}</span>{/if}
	</div>
	{#if decided}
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
	{:else if wrong}
		<p>The plan file on the Mac is not complete:</p>
		<ul>
			{#each policy.blockers as text (text)}<li>{text}</li>{/each}
		</ul>
	{:else}
		<PlanSetup {risk} {custodians} {reserve} />
	{/if}
</section>

<style>
	p,
	ul {
		margin: 0;
	}
	.lines {
		display: grid;
		gap: 0.625rem;
		padding: 0;
		list-style: none;
	}
	.lines .row {
		flex-wrap: wrap;
	}
</style>
