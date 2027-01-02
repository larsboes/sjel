<script lang="ts">
	import { untrack } from 'svelte';
	import { refreshAll, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { openWishes, wishlist } from '#lib/gear/lists.js';
	import { connection } from '#lib/memory/browser.svelte.js';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import Filters from '#lib/ui/Filters.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';
	import { euro } from '../format.js';
	import GearHead from '../GearHead.svelte';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const only = $derived(get('only'));
	const list = $derived(wishlist(data.items, search, only, (id) => data.pictures[id] ?? ''));
	/** The offline copy shows what this device saw last, and a change needs the server. */
	const editable = $derived(data.editable && !connection.lostAt);
	const open = $derived(editable ? openWishes(data.items).length : 0);
	const isQueue = (title: string) => title === 'Buy next';
	const host = (address: string) => new URL(address).hostname.replace(/^www\./, '');

	const kinds = $derived([...new Set(data.items.map((item) => item.kind))].sort());
	const form = $derived(data.form.map((field) => (field.name === 'shop_url' ? { ...field, label: 'Shop link' } : field.name === 'category' ? { ...field, suggest: kinds } : field)));
	let sheet = $state<ReturnType<typeof RecordForm>>();
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			sheet?.open();
			replaceState('', {});
		});
	});
	const deleted = $derived(page.state.deleted);
	let message = $derived(deleted ? `Deleted “${deleted.name}”.` : '');
	let batch = $derived(deleted?.batch ?? '');
	async function added(wish: { name: string; batch: string }) {
		[message, batch] = [`Added “${wish.name}”.`, wish.batch];
		await refreshAll();
	}
</script>

<GearHead title="Wishlist" editable={data.editable}>
	{#if editable}<button type="button" class="button primary icon" aria-label="New wish" onclick={() => sheet?.open()}><Icon name="plus" /></button>{/if}
</GearHead>
<Undo bind:message bind:batch />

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

{#if data.editable}
	<RecordForm bind:this={sheet} kind="items" one="wish" {form} preset={{ status: 'wishlist', category: '' }} saved={added} />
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
