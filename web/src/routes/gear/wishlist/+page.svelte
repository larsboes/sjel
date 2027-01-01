<script lang="ts">
	import { page } from '$app/state';
	import { openWishes, wishlist } from '#lib/gear/lists.js';
	import Filters from '#lib/ui/Filters.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';
	import { euro } from '../format.js';
	import GearHead from '../GearHead.svelte';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const only = $derived(get('only'));
	const list = $derived(wishlist(data.items, search, only, (id) => data.pictures[id] ?? ''));
	const open = $derived(data.editable ? openWishes(data.items).length : 0);
	const isQueue = (title: string) => title === 'Buy next';
	const host = (address: string) => new URL(address).hostname.replace(/^www\./, '');
</script>

<GearHead title="Wishlist" editable={data.editable} />

{#if open}
	<p><a class="button" href="/gear/wishlist/decide">Decide on {counted(open, 'wish', 'wishes')}</a></p>
{/if}
{#if list.total}
	<Filters
		label="Search the wishlist"
		{search}
		name="only"
		legend="Plan or kind"
		options={list.options}
		selected={only}
		result="{list.count} of {counted(list.total, 'wish', 'wishes')}"
	/>
	{#each list.groups as group (group.title)}
		{const thumbs = $derived(group.rows.some((wish) => wish.picture))}
		<section class="block">
			<h2>{group.title} <span class="count">{group.rows.length}</span></h2>
			<svelte:element this={isQueue(group.title) ? 'ol' : 'ul'} class="rows" role="list">
				{#each group.rows as wish (wish.id)}
					<li class={{ beside: thumbs || isQueue(group.title) }}>
						{#if isQueue(group.title)}<span class="order number">{wish.priority}</span>{/if}
						{#if wish.picture}
							<img class="thumb" src={wish.picture} alt="" loading="lazy" decoding="async" />
						{:else if thumbs}
							<span class="thumb blank" aria-hidden="true">{wish.name.charAt(0)}</span>
						{/if}
						<div class="wish">
							<div class="row">
								<a class="name" href="/gear/{encodeURIComponent(wish.id)}">{wish.name}</a>
								<span class="facts">
									{#if wish.price !== null}<span>{euro(wish.price)}</span>{/if}
									<span>{wish.detail}</span>
								</span>
							</div>
							{#if wish.decision}<p class="muted small">{wish.decision}</p>{/if}
							{#if wish.next}<p class="small">Next: {wish.next}</p>{/if}
							{#if wish.shop || wish.compare}
								<p class="links small">
									{#if wish.shop}<a href={wish.shop} rel="noreferrer">{host(wish.shop)}</a>{/if}
									{#if wish.compare}<a href={wish.compare} rel="noreferrer">Compare prices</a>{/if}
								</p>
							{/if}
						</div>
					</li>
				{/each}
			</svelte:element>
		</section>
	{:else}
		<p class="empty">No wish matches. <a href="/gear/wishlist">Show the whole wishlist</a></p>
	{/each}
{:else}
	<p class="empty">The wishlist is empty.</p>
{/if}

<style>
	.beside {
		display: flex;
		align-items: start;
		gap: 0.75rem;
	}
	.thumb {
		flex: none;
		width: 2.75rem;
		height: 2.75rem;
		border-radius: var(--radius-small);
		object-fit: cover;
	}
	.blank {
		display: grid;
		place-items: center;
		background: var(--fill);
		color: var(--muted);
		font-weight: 600;
	}
	.order {
		flex: none;
		width: 1.25rem;
		color: var(--accent);
		font-weight: 640;
	}
	.wish {
		flex: 1;
		min-width: 0;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.125rem;
	}
	.links {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1.25rem;
	}
	.links a {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		margin-bottom: -0.5rem;
	}
</style>
