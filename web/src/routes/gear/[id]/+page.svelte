<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';
	import EditItem from './EditItem.svelte';
	import ItemFacts from '../ItemFacts.svelte';

	let { data } = $props();
	const { item } = $derived(data);
	let sheet = $state<ReturnType<typeof EditItem>>();
	let about = $state<ReturnType<typeof RecordForm>>();
	let message = $state('');
	let batch = $state('');

	const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
	const wish = $derived(item.wish);
	const list = $derived(item.status === 'wishlist' ? { href: '/gear/wishlist', name: 'Wishlist' } : { href: '/gear', name: 'Gear' });

	async function savedAbout(result: { name: string; batch: string; deleted: boolean }) {
		if (result.deleted) return goto(list.href, { state: { deleted: { name: result.name, batch: result.batch } } });
		await saved({ batch: result.batch, changed: result.batch ? 1 : 0 });
	}
	async function saved(result: { batch: string; changed: number }) {
		message = result.changed ? 'Saved.' : 'Nothing was different.';
		batch = result.batch;
		await refreshAll();
	}
</script>

<svelte:head><title>{item.name} · Gear · Sjel</title></svelte:head>

<div class="block">
	<p><a class="back" href={list.href}>{list.name}</a></p>
	<OntologyTrail context={data.ontology} mode="crumbs" />
	<div class="page-head">
		<h1>{item.name}</h1>
		{#if data.editable}
			<span class="actions">
				<button type="button" class="button" onclick={() => about?.open()}>Name and note</button>
				<button type="button" class="button" onclick={() => sheet?.open()}>Edit</button>
			</span>
		{/if}
	</div>
	<p class="tags">
		<span class={['tag', item.status === 'wishlist' && 'strong']}>{upper(item.status)}</span>
		<span class="tag">{upper(item.kind)}</span>
		{#each wish.plans as plan (plan)}<span class="tag">{plan}</span>{/each}
	</p>
	{#if !data.editable}
		<p class="muted small">Read-only, because the vault still owns the items. Change the note in the vault.</p>
	{/if}
	<Undo bind:message bind:batch />
</div>

<ItemFacts {data} />

<OntologyTrail context={data.ontology} />

<details>
	<summary>Everything stored</summary>
	<dl class="stored">
		<div><dt>Source</dt><dd>{data.source}</dd></div>
		{#each [...data.fields, ...data.extra] as { name, value }, i (i)}
			<div><dt>{name}</dt><dd>{value || '(empty)'}</dd></div>
		{/each}
		{#each data.links as link, i (i)}
			<div>
				<dt>Link</dt>
				<dd>
					{#if link.item}<a href="/gear/{encodeURIComponent(link.item)}">{link.text}</a>{:else}{link.text}{/if}
				</dd>
			</div>
		{/each}
	</dl>
</details>

{#if data.editable}
	{#key item.id}
		<EditItem bind:this={sheet} {data} {saved} />
		<RecordForm bind:this={about} kind="items" one="item" form={data.more} record={{ id: item.id, name: item.name, revision: item.revision, text: data.text }} saved={savedAbout} />
	{/key}
{/if}

<style>
	.back {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		text-decoration: none;
	}
	h1 {
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.tags,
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
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
	.stored {
		display: grid;
		gap: 0.75rem;
		padding-top: 0.5rem;
		font-size: 0.875rem;
	}
</style>
