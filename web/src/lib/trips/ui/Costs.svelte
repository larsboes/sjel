<script lang="ts">
	import { mainItems } from '../apply.js';
	import { costsOf } from '../insights.js';
	import { nameOf, STATE_LABELS, STATES, type Item } from '../model.js';
	import { formatMoney } from '../money.js';
	import { shortDay } from '../time.js';
	import type { Planner } from './planner.svelte.js';

	let { planner, onselect }: { planner: Planner; onselect: (id: string) => void } = $props();
	const view = $derived(planner.view);
	const costs = $derived(costsOf(view.plan));
	const budget = $derived(view.plan.budget_minor);
	const spent = $derived(costs.totals.find((t) => t.currency === view.plan.currency)?.minor ?? 0);
	const all = $derived(view.plan.days.flatMap((day, i) => mainItems(day).filter((item) => item.kind !== 'note').map((item) => ({ item, when: day.date ? shortDay(day.date) : `Day ${i + 1}` }))));
	const booked = (item: Item) => item.kind === 'stay' || item.kind === 'transport' || !!item.booking;
	const groups = $derived([
		{ title: 'Stays and transport', rows: all.filter((r) => booked(r.item)) },
		{ title: 'Everything else', rows: all.filter((r) => !booked(r.item)) }
	]);
</script>

<div class="costs">
	<section class="panel sums">
		{#each costs.totals as total (total.currency)}
			<div class="sum">
				<p class="big number">{formatMoney(total.minor, total.currency)}</p>
				<p class="muted small number">{STATES.filter((s) => total.byState[s]).reverse().map((s) => `${STATE_LABELS[s]} ${formatMoney(total.byState[s], total.currency)}`).join(' · ')}</p>
			</div>
		{:else}
			<p class="big muted">No prices yet</p>
		{/each}
		<div class="hints muted small number">
			{#if budget !== null}<span>{spent > budget ? `${formatMoney(spent - budget, view.plan.currency)} over the budget of` : `${formatMoney(budget - spent, view.plan.currency)} left of`} {formatMoney(budget, view.plan.currency)}{costs.totals.length > 1 ? `, only ${view.plan.currency}` : ''}</span>{/if}
			{#if costs.missing}<span>{costs.missing} without a price, not in the total</span>{/if}
			{#if costs.alternatives}<span>{costs.alternatives} {costs.alternatives === 1 ? 'alternative is' : 'alternatives are'} not in the total</span>{/if}
		</div>
	</section>
	{#each groups.filter((g) => g.rows.length) as group (group.title)}
		<section class="block">
			<h2>{group.title}</h2>
			<ul class="rows" role="list">
				{#each group.rows as { item, when } (item.id)}
					<li class="line opens">
						<button type="button" onclick={() => onselect(item.id)}><span class="name">{nameOf(item, view.places)}</span><span class="muted small">{when}{item.booking ? ` · ${item.booking}` : ''}</span></button>
						<span class="right"><span class={['number', { muted: item.cost_minor === null }]}>{item.cost_minor === null ? 'No price' : formatMoney(item.cost_minor, item.currency)}</span><span class={['small', item.state === 'confirmed' ? 'sure' : 'muted']}>{STATE_LABELS[item.state]}</span></span>
					</li>
				{/each}
			</ul>
		</section>
	{:else}
		<p class="empty">The plan has no items yet.</p>
	{/each}
</div>

<style>
	.costs {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 2rem;
		max-width: 44rem;
	}
	.sums,
	.sum {
		display: grid;
		gap: 0.375rem;
	}
	.sums {
		gap: 1rem;
	}
	.hints {
		display: grid;
		gap: 0.125rem;
	}
	.big {
		font-size: 2rem;
		font-weight: 660;
		letter-spacing: -0.03em;
		line-height: 1.1;
	}
	.line {
		display: flex;
		justify-content: space-between;
		gap: 1rem;
	}
	button {
		display: grid;
		min-width: 0;
		padding: 0;
		border: 0;
		background: none;
		text-align: start;
		cursor: pointer;
	}
	button::after {
		content: '';
		position: absolute;
		inset: 0;
		border-radius: var(--radius);
	}
	button:focus-visible {
		outline: none;
	}
	button:focus-visible::after {
		outline: 2px solid var(--accent);
		outline-offset: -2px;
	}
	.right {
		display: grid;
		flex: none;
		text-align: end;
	}
	.sure {
		color: var(--accent);
	}
</style>
