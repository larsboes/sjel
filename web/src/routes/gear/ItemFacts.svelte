<script lang="ts">
	import type { PageData as ItemData } from './[id]/$types.js';
	import { counted } from '#lib/ui/text.js';
	import { when } from '../rooms/when.js';
	import { euro, weight } from './format.js';

	/** What an item is and where it is, for its page and for the panel beside the list. */
	let { data, narrow = false }: { data: ItemData; narrow?: boolean } = $props();
	const { item } = $derived(data);
	const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
	const facts = $derived(
		[
			['Room', data.room],
			['Shelf', data.shelf.name],
			['Brand', item.brand],
			['Size', item.size],
			['Colour', item.color],
			['Width × depth × height', data.measures],
			['Weight', item.packing.weight ? weight(item.packing.weight) : ''],
			['Packs', upper(item.packing.packable)],
			['Bag', upper(item.packing.bag)],
			['Kinds of trip', item.packing.tripTypes.join(', ')]
		].filter(([, value]) => value)
	);
	const wish = $derived(item.wish);
	const wanted = $derived(
		item.status === 'wishlist' && Boolean(wish.decision || wish.next || wish.priority || wish.shop || wish.compare || wish.price)
	);
</script>

<div class={['about', data.picture && !narrow && 'pictured']}>
{#if data.picture}
	<figure class={{ product: item.pictureSource }}>
		<img src={data.picture} alt="" decoding="async" />
		{#if item.pictureSource}<figcaption>Picture from <a href={item.pictureSource} rel="noreferrer">{new URL(item.pictureSource).hostname.replace(/^www\./, '')}</a></figcaption>{/if}
	</figure>
{/if}
<div class="words">
{#if wanted}
	<section class="panel block">
		<h2>Wish</h2>
		{#if wish.decision}<p>{wish.decision}</p>{/if}
		{#if wish.next}<p>Next: {wish.next}</p>{/if}
		<p class="facts">
			{#if wish.priority}<span>Number {wish.priority} to buy</span>{/if}
			{#if wish.price !== null}<span>{euro(wish.price)}</span>{/if}
			{#if wish.blackFriday}<span>Look again on Black Friday</span>{/if}
		</p>
		{#if wish.shop || wish.compare}
			<p class="actions">
				{#if wish.shop}<a class="button" href={wish.shop} rel="noreferrer">Open the shop</a>{/if}
				{#if wish.compare}<a class="button" href={wish.compare} rel="noreferrer">Compare prices</a>{/if}
			</p>
		{/if}
	</section>
{/if}

{#if facts.length}
	<dl class="panel detail">
		{#each facts as [name, value] (name)}
			<div>
				<dt>{name}</dt>
				<dd>
					{#if name === 'Shelf' && data.shelf.id}
						<a href="/gear/{encodeURIComponent(data.shelf.id)}">{value}</a>
					{:else}{value}{/if}
				</dd>
			</div>
		{/each}
	</dl>
{/if}

{#if data.scans.length}
	<details class="panel" data-sveltekit-reload>
		<summary class="name">Try in a room</summary>
		<ul class="rows" role="list">
			{#each data.scans as { flat, stamp } (flat + '/' + stamp)}
				<li class="row opens">
					<a href="/rooms/{encodeURIComponent(flat)}/{stamp}?try={encodeURIComponent(item.id)}">{flat} · {when(stamp)}</a>
				</li>
			{/each}
		</ul>
	</details>
{/if}
</div>
</div>

{#if data.holds.length}
	<section class="block">
		<h2>Holds {counted(data.holds.length, 'item')}</h2>
		<ul class="rows" role="list">
			{#each data.holds as row (row.id)}
				<li class="opens">
					<div class="row">
						<a class="name" href="/gear/{encodeURIComponent(row.id)}">{row.name}</a>
						<span class="facts">{row.detail}</span>
					</div>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if data.text.trim()}
	<section class="panel block">
		<h2>Note</h2>
		<p class="note">{data.text.trim()}</p>
	</section>
{/if}

<style>
	.about,
	.words {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 1rem;
	}
	.about:not(:has(img, .words > *)) {
		display: none;
	}
	@media (width >= 48rem) {
		.pictured {
			grid-template-columns: 18rem minmax(0, 1fr);
		}
	}
	img {
		width: 100%;
		aspect-ratio: 4 / 3;
		border-radius: var(--radius);
		object-fit: cover;
	}
	figure {
		display: grid;
		align-content: start;
		gap: 0.375rem;
		margin: 0;
	}
	/* A shop shows the whole product on white, so nothing is cut off. */
	.product img {
		background: white;
		object-fit: contain;
	}
	figcaption {
		color: var(--muted);
		font-size: 0.8125rem;
		overflow-wrap: anywhere;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	dl {
		margin: 0;
	}
	dt {
		color: var(--muted);
		font-size: 0.8125rem;
	}
	dd {
		margin: 0;
		overflow-wrap: anywhere;
	}
	.detail {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(10rem, 45%), 1fr));
		gap: 1.25rem 1.5rem;
	}
	.note {
		max-width: 42rem;
		white-space: pre-wrap;
		overflow-wrap: anywhere;
	}
</style>
