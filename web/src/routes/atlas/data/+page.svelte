<script lang="ts">
	import { tick } from 'svelte';
	import { page } from '$app/state';
	import { afterNavigate } from '$app/navigation';
	import { around, type Chart, type DataField, type DataLink } from '#lib/atlas/data.js';
	import { href } from '#lib/atlas/view.js';
	import { counted } from '#lib/ui/text.js';
	import Kind from './Kind.svelte';
	import Diagram from './Diagram.svelte';
	import LinkMatrix from './LinkMatrix.svelte';

	let { data } = $props();

	const byId = $derived(new Map(data.model.tables.map((t) => [t.id, t])));
	const kindOfTable = $derived(new Map<string, string>(data.kinds.kinds.flatMap((k) => (k.records ? [[k.records, k.id] as const] : []))));
	const tableOfKind = (records: string | null) => (records ? (byId.get(records) ?? null) : null);
	const at = $derived(byId.get(page.url.searchParams.get('at') ?? '') ?? null);
	const lost = $derived(page.url.searchParams.has('at') && !at);
	const links = $derived(at ? around(data.model, at.id) : null);
	const kind = $derived(data.kinds.kinds.find((k) => k.id === page.url.searchParams.get('kind')) ?? null);
	const noKind = $derived(page.url.searchParams.has('kind') && !kind);
	const view = $derived(page.url.searchParams.has('at') || page.url.searchParams.get('view') === 'tables' ? 'tables' : data.links ? 'links' : 'kinds');
	const tables = $derived(view === 'tables');
	const EDGE_SOURCES = [
		{ id: 'record', label: 'Stored' },
		{ id: 'confirmed', label: 'Confirmed' },
		{ id: 'inventory', label: 'Snapshot' },
		{ id: 'found', label: 'Inferred' }
	] as const;
	let shownSources = $state(new Set<string>(EDGE_SOURCES.map((s) => s.id)));
	function toggleSource(id: string) {
		const next = new Set(shownSources);
		if (next.has(id) && next.size > 1) next.delete(id);
		else next.add(id);
		shownSources = next;
	}
	const charts = $derived({
		tables: {
			groups: data.model.groups,
			boxes: data.model.tables.map(({ id, title, group, rows }) => ({ id, title, group, count: rows })),
			links: data.model.links.map(({ from, to, enforced }) => ({ from, to, solid: enforced }))
		},
		kinds: {
			groups: data.kinds.groups,
			boxes: data.kinds.kinds.map(({ id, title, group, records }) => ({
				id,
				title,
				group,
				count: records ? byId.get(records)?.rows : undefined
			})),
			links: kindLinks(data.kinds, shownSources)
		}
	} satisfies Record<string, Chart>);
	/** One line for each pair, also when several links lead from one kind to the other. */
	function kindLinks({ links }: typeof data.kinds, sources: ReadonlySet<string>): Chart['links'] {
		const lines = new Map<string, Chart['links'][number]>();
		for (const link of links) {
			if (!sources.has(link.source)) continue;
			for (const from of link.from)
				for (const to of link.to) {
					const line = lines.get(`${from} ${to}`) ?? { from, to, solid: false };
					line.solid ||= link.source === 'record';
					lines.set(`${from} ${to}`, line);
				}
		}
		return [...lines.values()];
	}
	const title = (id: string) => byId.get(id)?.title ?? id;

	let heading = $state<HTMLElement>();
	// The answer stands above the diagram on a phone, so a choice moves there.
	afterNavigate(async ({ from, to }) => {
		if (!(at || kind) || from?.url.pathname !== to?.url.pathname) return;
		await tick();
		heading?.focus({ preventScroll: true });
		heading?.scrollIntoView({ block: 'nearest' });
	});
</script>

<svelte:head><title>{at || kind ? `${(at ?? kind)!.title} · ` : ''}Data · Atlas · Sjel</title></svelte:head>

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
			{#if view === 'tables'}
				What this app keeps, read from its own database: {counted(data.model.tables.length, 'table')} and how they connect.
			{:else if view === 'links'}
				How many links each pair of kinds has, and where none exist yet.
			{:else}
				{counted(data.kinds.kinds.length, 'kind')} of things, how they connect, and what you or an agent can do with them.
			{/if}
		</p>
		<nav class="segments" aria-label="What the diagram shows" data-sveltekit-reset="false">
			<a href="/atlas/data" aria-current={view === 'kinds' ? 'page' : undefined}>Kinds</a>
			<a href="/atlas/data?view=tables" aria-current={view === 'tables' ? 'page' : undefined}>Tables</a>
			<a href="/atlas/data?view=links" aria-current={view === 'links' ? 'page' : undefined}>Links</a>
		</nav>
	</header>

	{#if lost}<p class="notice">There is no table with this name.</p>{/if}
	{#if noKind}<p class="notice">There is no kind with this name.</p>{/if}

	{#if data.links}
		<LinkMatrix data={data.links} />
	{:else if !tables}
	<div class="filters" role="group" aria-label="Show links by source">
		{#each EDGE_SOURCES as s (s.id)}
			<button type="button" class={['chip', { active: shownSources.has(s.id) }]} aria-pressed={shownSources.has(s.id)} onclick={() => toggleSource(s.id)}>{s.label}</button>
		{/each}
	</div>
	<div class="board">
		<aside aria-label="Details">
			{#if kind}
				<h2 bind:this={heading} tabindex="-1">{kind.title}</h2>
				<Kind
					model={data.kinds}
					{kind}
					table={tableOfKind(kind.records)}
					broken={data.health.brokenByKind[kind.id] ?? 0}
					brokenRefs={data.health.brokenRefs.filter((r) => r.kind === kind.id)}
				/>
			{:else}
				<h2>Pick a kind</h2>
				<p class="muted">It shows its links, its fields and its actions. A solid line is in the records. A dashed line comes from a scan or an inventory, or you confirm it in Explore.</p>
				{#if data.health.brokenLinks > 0 || data.health.itemsWithoutRoom > 0}
					<div class="health">
						<h3>Data health</h3>
						<ul role="list" class="small">
							{#if data.health.brokenLinks > 0}
								<li>
									{counted(data.health.brokenLinks, 'unresolved link')} in
									{#each Object.keys(data.health.brokenByKind) as k, i (k)}{i ? ', ' : ''}<a href="/atlas/data?kind={k}">{k}</a>{/each}
								</li>
							{/if}
							{#if data.health.itemsWithoutRoom > 0}
								<li>
									<details>
										<summary><a href="/gear">{counted(data.health.itemsWithoutRoom, 'owned item')}</a> without a room</summary>
										<ul role="list">
											{#each data.health.itemsMissingRoom as item (item.id)}
												<li><a href={item.href}>{item.name}</a></li>
											{/each}
										</ul>
									</details>
								</li>
							{/if}
						</ul>
					</div>
				{/if}
			{/if}
		</aside>
		<Diagram chart={charts.kinds} at={kind?.id ?? null} near={kind && around(charts.kinds, kind.id).near} href={(id) => (id ? `/atlas/data?kind=${id}` : '/atlas/data')} unit={['record', 'records']} />
	</div>
	{:else}
	<div class="board">
		<aside aria-label="Details">
			{#if at && links}
				<h2 bind:this={heading} tabindex="-1">{at.title}</h2>
				<p>{at.summary}</p>
				<p class="muted small">
					{counted(at.rows, 'row')} in <code>{at.id}</code>{#if at.owner}. {at.owner === 'app' ? 'This app owns it.' : 'The vault owns it, so it is read-only here.'}{/if}{#if at.latestChange} Last change {at.latestChange.slice(0, 10)}.{/if}
				</p>
				{#if kindOfTable.get(at.id)}
					<p><a class="button small" href="/atlas/data?kind={kindOfTable.get(at.id)}">See kind in ontology</a></p>
				{/if}
				{@render ends('Points to', links.out, 'to')}
				{@render ends('Used by', links.back, 'from')}
				{#if at.inside.length}
					<h3>What can be filled in <span class="muted number">{at.inside.length}</span></h3>
					{@render fields(at.inside)}
				{/if}
				<h3>Columns <span class="muted number">{at.fields.length}</span></h3>
				{@render fields(at.fields)}
				<p><a href="/atlas/data?view=tables" data-sveltekit-reset="false">Show all tables</a></p>
			{:else}
				<h2>Pick a table</h2>
				<p class="muted">It shows its fields and what it points to. A dashed line is a link that only the app knows.</p>
			{/if}
		</aside>
		<Diagram chart={charts.tables} at={at?.id ?? null} near={links?.near ?? null} href={(id) => (id ? `/atlas/data?at=${id}` : '/atlas/data?view=tables')} unit={['row', 'rows']} />
	</div>
	{/if}

	{#if data.stores.length && view !== 'links'}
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
	nav {
		width: fit-content;
		margin-top: 1rem;
	}
	.filters {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.filters .chip.active {
		background: color-mix(in oklab, var(--accent) 18%, transparent);
		border-color: var(--accent);
	}
	.health {
		margin-top: 1rem;
		padding-top: 0.75rem;
		border-top: 1px solid var(--line);
	}
	aside {
		min-width: 0;
	}
	aside > :global(p) {
		margin-top: 0.5rem;
	}
	aside h2 {
		font-size: 1.25rem;
	}
	aside h2:not(:focus-visible) {
		outline: none;
	}
	aside :global(h3) {
		margin: 1.25rem 0 0.25rem;
		font-size: 0.875rem;
	}
	aside :global(li) {
		padding-block: 0.25rem;
	}
	aside :global(li a) {
		display: inline-block;
		padding-block: 0.125rem;
	}
	aside :global(.fields li) {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0 0.75rem;
		border-top: 1px solid var(--line);
	}
	@media (pointer: coarse) {
		aside :global(li a) {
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
