<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import { answers, describe, measures, openWishes, title } from '#lib/gear/lists.js';
	import { send } from '#lib/records/send.js';
	import Undo from '#lib/records/Undo.svelte';
	import { counted } from '#lib/ui/text.js';
	import { euro } from '../../format.js';
	import GearHead from '../../GearHead.svelte';

	let { data } = $props();
	/** Not saved: a skipped wish is open again on the next visit. */
	let skipped = $state<string[]>([]);
	let message = $state('');
	let batch = $state('');
	let busy = $state(false);

	const open = $derived(openWishes(data.items));
	const left = $derived(open.filter(({ item }) => !skipped.includes(item.id)));
	const current = $derived(left[0]);
	const item = $derived(current?.item);
	const mine = $derived(current?.mine ?? []);
	const OWNED = 5;
	const DONE = { buy: 'is in Buy next.', later: 'waits for later.', drop: 'is off the wishlist and still in Gear, under Retired.' };

	async function answer(choice: keyof typeof DONE) {
		if (!item || busy) return;
		const { id, name, revision } = item;
		busy = true;
		const result = await send<{ batch: string }>('PATCH', `/api/records/items/${encodeURIComponent(id)}`, {
			revision,
			values: answers(data.items)[choice]
		});
		if ('problem' in result) {
			message = result.problem;
			batch = '';
		} else {
			message = `${name} ${DONE[choice]}`;
			batch = result.done.batch;
		}
		await refreshAll();
		busy = false;
	}
	function skip() {
		if (item) skipped.push(item.id);
		message = '';
		batch = '';
	}
</script>

<GearHead title="Decide" editable={data.editable} />
<Undo bind:message bind:batch />

{#if !data.editable}
	<p class="empty">The vault still owns the items, so a decision cannot be saved here.</p>
{:else if item}
	<article class="panel block">
		<p class="muted small">{counted(left.length, 'wish', 'wishes')} left</p>
		<h2><a href="/gear/{encodeURIComponent(item.id)}">{item.name}</a></h2>
		{#if data.pictures[item.id]}<img src={data.pictures[item.id]} alt="" decoding="async" />{/if}
		<p class="tags">
			<span class="tag">{title(item.kind)}</span>
			{#each item.wish.plans as plan (plan)}<span class="tag">{plan}</span>{/each}
		</p>
		{#if item.wish.price !== null || describe(item) || measures(item)}
			<p>{[item.wish.price === null ? '' : euro(item.wish.price), ...new Set([describe(item), measures(item)])].filter(Boolean).join(' · ')}</p>
		{/if}
		{#if item.wish.shop || item.wish.compare}
			<p class="tags">
				{#if item.wish.shop}<a class="button quiet" href={item.wish.shop} rel="noreferrer">Shop</a>{/if}
				{#if item.wish.compare}<a class="button quiet" href={item.wish.compare} rel="noreferrer">Compare prices</a>{/if}
			</p>
		{/if}
		{#if mine.length}
			<div>
				<h3>You own {mine.length} in {title(item.kind)}</h3>
				<ul>
					{#each mine.slice(0, OWNED) as own (own.id)}<li><a href="/gear/{encodeURIComponent(own.id)}">{own.name}</a></li>{/each}
				</ul>
				{#if mine.length > OWNED}<a class="small" href="/gear?kind={encodeURIComponent(item.kind)}&state=owned">Show all {mine.length}</a>{/if}
			</div>
		{/if}
		<div class="answers">
			<button type="button" class="button primary" disabled={busy} onclick={() => answer('buy')}>Buy next</button>
			<button type="button" class="button" disabled={busy} onclick={() => answer('later')}>Later</button>
			<button type="button" class="button" disabled={busy} onclick={() => answer('drop')}>Drop</button>
			<button type="button" class="button quiet" disabled={busy} onclick={skip}>Skip</button>
		</div>
	</article>
{:else if skipped.length && open.length}
	<p class="empty">
		You skipped {counted(open.length, 'wish', 'wishes')}.
		<button type="button" class="button quiet" onclick={() => (skipped = [])}>Go through them again</button>
	</p>
{:else}
	<p class="empty">Every wish has a decision. <a href="/gear/wishlist">Open the wishlist</a></p>
{/if}

<style>
	h2 {
		margin: 0;
		overflow-wrap: anywhere;
	}
	h3 {
		margin: 0 0 0.25rem;
		font-size: 0.9375rem;
	}
	ul {
		margin: 0;
		padding-left: 1.125rem;
	}
	li a {
		display: inline-block;
		padding-block: 0.25rem;
	}
	img {
		max-width: 100%;
		max-height: 16rem;
		border-radius: var(--radius-small);
		object-fit: contain;
	}
	.tags {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.answers {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(8rem, 1fr));
		gap: 0.5rem;
	}
</style>
