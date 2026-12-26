<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { packing } from '#lib/gear/lists.js';
	import { counted } from '#lib/ui/text.js';
	import { weight } from '../format.js';
	import GearHead from '../GearHead.svelte';

	let { data } = $props();
	const chosen = $derived(page.url.searchParams.getAll('trip').slice(0, 50).map((t) => t.slice(0, 200).toLowerCase()));
	const list = $derived(packing(data.items, chosen));
	let form = $state<HTMLFormElement>();

	function update() {
		const query = new URLSearchParams([...new FormData(form)].map(([k, v]) => [k, String(v)]));
		goto(`?${query}`, { replace: true, reset: false });
	}
</script>

<GearHead title="Packing" editable={data.editable} />

{#if data.trip}
	<ul class="rows" role="list">
		<li class="row opens">
			<a class="name" href="/trips/{encodeURIComponent(data.trip.id)}?view=packing">Pack for {data.trip.title}</a>
			<span class="facts">{data.trip.packed} of {data.trip.total} packed</span>
		</li>
	</ul>
{/if}

{#if list.total}
	<form bind:this={form} onchange={update}>
		<fieldset>
			<legend>What kind of trip?</legend>
			{#each list.types as type (type.value)}
				<label class="chip">
					<input type="checkbox" name="trip" value={type.value} checked={chosen.includes(type.value)} />
					{type.label} <span class="number">{type.count}</span>
				</label>
			{/each}
		</fieldset>
		<noscript><button class="button">Show</button></noscript>
	</form>

	<dl role="status">
		<div>
			<dt>Items</dt>
			<dd>{list.count}</dd>
		</div>
		<div>
			<dt>In the bags</dt>
			<dd>{weight(list.weight.bags)}</dd>
		</div>
		<div>
			<dt>Worn</dt>
			<dd>{weight(list.weight.worn)}</dd>
		</div>
		{#if list.weight.unknown}
			<p class="muted small">{counted(list.weight.unknown, 'item has', 'items have')} no weight, so the real sum is higher.</p>
		{/if}
	</dl>

	{#each list.bags as bag (bag.title)}
		<section class="block">
			<div class="row">
				<h2>{bag.title} <span class="count">{bag.rows.length}</span></h2>
				{#if bag.weight}<span class="facts">{weight(bag.weight)}</span>{/if}
			</div>
			<ul class="rows" role="list">
				{#each bag.rows as item (item.id)}
					<li class="opens">
						<div class="row">
							<a class="name" href="/gear/{encodeURIComponent(item.id)}">{item.name}</a>
							<span class="facts">
								<span>{item.detail}</span>
								{#if item.weight}<span>{weight(item.weight)}</span>{/if}
							</span>
						</div>
					</li>
				{/each}
			</ul>
		</section>
	{:else}
		<p class="empty">No item fits these kinds of trip.</p>
	{/each}
{:else}
	<p class="empty">No item says how it packs yet.</p>
{/if}

<style>
	fieldset {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	legend {
		margin-bottom: 0.625rem;
		padding: 0;
		font-weight: 550;
	}
	dl {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem 2.5rem;
		margin: 0;
	}
	dt {
		color: var(--muted);
		font-size: 0.8125rem;
	}
	dd {
		margin: 0;
		font-size: 1.5rem;
		font-weight: 640;
		font-variant-numeric: tabular-nums;
		letter-spacing: -0.02em;
	}
	dl p {
		flex: 1 0 100%;
	}
	section > .row > h2 {
		flex: 1 1 auto;
	}
</style>
