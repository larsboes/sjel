<script lang="ts">
	import { tick } from 'svelte';
	import { page } from '$app/state';
	import { afterNavigate } from '$app/navigation';
	import { around, type DataField, type DataLink } from '#lib/atlas/data.js';
	import { href } from '#lib/atlas/view.js';
	import { counted } from '#lib/ui/text.js';
	import Diagram from './Diagram.svelte';

	let { data } = $props();

	const byId = $derived(new Map(data.model.tables.map((t) => [t.id, t])));
	const at = $derived(byId.get(page.url.searchParams.get('at') ?? '') ?? null);
	const lost = $derived(page.url.searchParams.has('at') && !at);
	const links = $derived(at ? around(data.model, at.id) : null);
	const title = (id: string) => byId.get(id)?.title ?? id;

	let heading = $state<HTMLElement>();
	// The answer stands above the diagram on a phone, so a choice moves there.
	afterNavigate(async ({ from, to }) => {
		if (!at || from?.url.pathname !== to?.url.pathname) return;
		await tick();
		heading?.focus({ preventScroll: true });
		heading?.scrollIntoView({ block: 'nearest' });
	});
</script>

<svelte:head><title>{at ? `${at.title} · ` : ''}Data · Atlas · Sjel</title></svelte:head>

{#snippet fields(list: DataField[])}
	<ul class="fields" role="list">
		{#each list as f (f.name)}
			<li>
				<span>{f.label}{#if f.key}&ensp;<span class="tag">Key</span>{/if}</span>
				<span class="muted small">{f.type}{f.optional ? ', optional' : ''}</span>
			</li>
		{/each}
	</ul>
{/snippet}

{#snippet ends(name: string, list: DataLink[], end: 'from' | 'to')}
	{#if list.length}
		<h3>{name}</h3>
		<ul role="list" data-sveltekit-reset="false">
			{#each list as l (l.from + l.to + l.via)}
				<li>
					<a href="/atlas/data?at={l[end]}">{title(l[end])}</a>
					<span class="muted small">by {l.via.replaceAll('_', ' ')}{l.enforced ? '' : ', not checked by the database'}</span>
				</li>
			{/each}
		</ul>
	{/if}
{/snippet}

<div class="page" data-wide>
	<header>
		<p class="small"><a href="/atlas">Atlas</a></p>
		<h1>Data</h1>
		<p class="muted">
			What this app keeps, read from its own database: {counted(data.model.tables.length, 'table')} and how they connect.
		</p>
	</header>

	{#if lost}<p class="notice">There is no table with this name.</p>{/if}

	<div class="board">
		<aside aria-label="Details">
			{#if at && links}
				<h2 bind:this={heading} tabindex="-1">{at.title}</h2>
				<p>{at.summary}</p>
				<p class="muted small">
					{counted(at.rows, 'row')} in <code>{at.id}</code>{#if at.owner}. {at.owner === 'app' ? 'This app owns it.' : 'The vault owns it, so it is read-only here.'}{/if}
				</p>
				{@render ends('Points to', links.out, 'to')}
				{@render ends('Used by', links.back, 'from')}
				{#if at.inside.length}
					<h3>What can be filled in <span class="muted number">{at.inside.length}</span></h3>
					{@render fields(at.inside)}
				{/if}
				<h3>Columns <span class="muted number">{at.fields.length}</span></h3>
				{@render fields(at.fields)}
				<p><a href="/atlas/data" data-sveltekit-reset="false">Show all tables</a></p>
			{:else}
				<h2>Pick a table</h2>
				<p class="muted">It shows its fields and what it points to. A dashed line is a link that only the app knows.</p>
			{/if}
		</aside>
		<Diagram model={data.model} at={at?.id ?? null} near={links?.near ?? null} />
	</div>

	{#if data.stores.length}
	<section class="block">
		<h2>Where data lives <span class="count">{data.stores.length}</span></h2>
		<p class="muted">Every place on the map that keeps data, and who touches it.</p>
		<ul class="rows columns" role="list">
			{#each data.stores as store (store.id)}
				<li class="row">
					<a href={href({ at: store.id })}>{store.name}</a>
					<span class="small">{store.summary}</span>
					{#each store.facts as fact (fact.title)}
						<span class="muted small">{fact.title}: {fact.things.map((t) => t.name).join(', ')}</span>
					{/each}
				</li>
			{/each}
		</ul>
	</section>
	{/if}
</div>

<style>
	.page,
	.board {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.75rem;
	}
	aside {
		min-width: 0;
	}
	aside > p {
		margin-top: 0.5rem;
	}
	aside h2 {
		font-size: 1.25rem;
	}
	aside h2:not(:focus-visible) {
		outline: none;
	}
	aside h3 {
		margin: 1.25rem 0 0.25rem;
		font-size: 0.875rem;
	}
	aside li {
		padding-block: 0.25rem;
	}
	aside li a {
		display: inline-block;
		padding-block: 0.125rem;
	}
	.fields li {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0 0.75rem;
		border-top: 1px solid var(--line);
	}
	@media (pointer: coarse) {
		aside li a {
			padding-block: 0.625rem;
		}
	}
	@media (width >= 75rem) {
		.board {
			grid-template-columns: minmax(0, 1fr) 18rem;
			align-items: start;
		}
		aside {
			grid-area: 1 / 2;
		}
	}
</style>
