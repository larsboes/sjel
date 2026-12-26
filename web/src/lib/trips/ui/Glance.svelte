<script lang="ts">
	import { MediaQuery } from 'svelte/reactivity';
	import { mainItems } from '../apply.js';
	import { betweenItems, continuingStays, costsOf, nightsWithoutStay } from '../insights.js';
	import { appleMaps, BETWEEN, directions, googleMaps, targetOf, type Target } from '../maps.js';
	import { blankItem, type Day } from '../model.js';
	import { formatMoney } from '../money.js';
	import { shortDay } from '../time.js';
	import type { Planner } from './planner.svelte.js';

	/** What a look at the whole trip and the open day should tell, when no item is open. */
	let { planner, day }: { planner: Planner; day: Day } = $props();
	const view = $derived(planner.view);
	const costs = $derived(costsOf(view.plan));
	const nights = $derived(nightsWithoutStay(view.plan));
	const clashes = $derived(view.plan.days.filter((d) => [...betweenItems(view.plan, d).values()].some((b) => b.kind !== 'free')));
	const named = (days: Day[]) => days.map((d) => (d.date ? shortDay(d.date) : `Day ${view.plan.days.indexOf(d) + 1}`)).join(', ');
	const spots = $derived(mainItems(day).flatMap((item) => ({ id: item.id, to: targetOf(item, view.places) })).filter((s): s is { id: string; to: Target } => s.to !== null));

	/** The stay of the night before is where the day starts. */
	const way = $derived([...continuingStays(view.plan, view.plan.days.indexOf(day)).map((s) => targetOf(s.item, view.places)).filter((t) => t !== null), ...spots.map((s) => s.to)]);
	const phone = new MediaQuery('pointer: coarse', true);
	const links = $derived(directions(way, phone.current ? BETWEEN.phone : BETWEEN.other));

	function add(id: string) {
		const place = view.places[id]!;
		const stay = place.kind === 'hotel';
		const item = blankItem(crypto.randomUUID(), view.plan, { place_id: id, kind: stay ? 'stay' : 'activity', end_days: stay ? 1 : 0 });
		void planner.change(`Added ${place.name}`, [{ type: 'add_item', day_id: day.id, item }]);
	}
</script>

<div class="glance">
	{#if costs.totals.length || costs.missing}
		<section>
			<h3>Trip total</h3>
			{#each costs.totals as total (total.currency)}
				<p class="total number">{formatMoney(total.minor, total.currency)}</p>
			{:else}
				<p class="total muted">No prices yet</p>
			{/each}
			{#if costs.missing}<p class="muted small">{costs.missing} without a price, not in the total</p>{/if}
		</section>
	{/if}
	{#if nights.length || clashes.length}
		<section>
			<h3>To check</h3>
			{#if nights.length}<p class="warn">{nights.length === 1 ? 'No stay for the night of' : 'No stay for the nights of'} {named(nights)}</p>{/if}
			{#if clashes.length}<p class="warn">Times that do not fit on {named(clashes)}</p>{/if}
		</section>
	{/if}
	{#if view.loose.length}
		<section>
			<h3>Saved for this trip</h3>
			<ul role="list">
				{#each view.loose as id (id)}
					<li>
						<span>{view.places[id]!.name} <span class="muted small">{view.places[id]!.kind}</span></span>
						{#if !planner.readonly}<button type="button" class="button quiet" onclick={() => add(id)}>Add<span class="visually-hidden"> {view.places[id]!.name} to this day</span></button>{/if}
					</li>
				{/each}
			</ul>
		</section>
	{/if}
	{#if spots.length}
		<section>
			<h3>Places of this day</h3>
			<ul role="list">
				{#each spots as { id, to } (id)}
					<li>
						<span>{to.name}</span>
						<span class="maps"><a href={appleMaps(to)} rel="noreferrer">Apple<span class="visually-hidden"> Maps: {to.name}</span></a><a href={googleMaps(to)} rel="noreferrer">Google<span class="visually-hidden"> Maps: {to.name}</span></a></span>
					</li>
				{/each}
			</ul>
			{#if links.length}
				<p class="way">{#each links as link, i (link.from)}<a href={link.url} rel="noreferrer">{links.length === 1 ? 'Directions for the day' : `Directions, part ${i + 1}`}</a>{/each}</p>
				{#if links.length > 1}<p class="muted small">A link to Google Maps has at most {phone.current ? BETWEEN.phone : BETWEEN.other} stops between its ends here, so the day has {links.length} parts.</p>{/if}
			{/if}
		</section>
	{/if}
</div>

<style>
	.glance {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 1.75rem;
	}
	section {
		display: grid;
		gap: 0.25rem;
	}
	h3 {
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 550;
	}
	.total {
		font-size: 1.5rem;
		font-weight: 640;
		letter-spacing: -0.02em;
		line-height: 1.25;
	}
	.warn {
		color: var(--warn);
	}
	li {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		min-height: var(--target);
	}
	.way {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1rem;
	}
	.way a {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
	}
	.maps {
		display: flex;
		flex: none;
		margin-right: -0.5rem;
	}
	.maps a {
		display: grid;
		place-items: center;
		min-width: var(--target);
		min-height: var(--target);
		padding: 0 0.5rem;
		font-size: 0.875rem;
		font-weight: 550;
		text-decoration: none;
	}
</style>
