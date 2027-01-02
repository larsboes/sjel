<script lang="ts">
	// One kind of record: what it links to, what may be done with it and what can be filled in.
	import type { BrokenRef, DataTable } from '#lib/atlas/data.js';
	import type { Model, ModelKind } from '#lib/server/records/model.js';
	import { counted } from '#lib/ui/text.js';

	let { model, kind, table = null, broken = 0, brokenRefs = [] }: {
		model: Model;
		kind: ModelKind;
		table?: DataTable | null;
		broken?: number;
		brokenRefs?: BrokenRef[];
	} = $props();

	const LIST_PAGES: Record<string, string> = {
		task: '/tasks',
		goal: '/life',
		pin: '/life/board',
		gear: '/gear',
		place: '/places',
		person: '/people',
		event: '/events',
		application: '/applications',
		book: '/books',
		trip: '/trips',
		project: '/projects',
		reading: '/reading',
		hours: '/calendar/hours',
		technology: '/tools',
		package: '/tools/packages',
		room: '/rooms',
		flat: '/rooms',
		scan: '/rooms'
	};
	const exploreScope = $derived(kind.group === 'Technology' ? 'Technology' : 'All');
	const listHref = $derived(LIST_PAGES[kind.id] ?? null);
	const titles = $derived(new Map(model.kinds.map((k) => [k.id, k.title])));
	const links = $derived({
		out: model.links.filter((l) => l.from.includes(kind.id)).map((l) => ({ ...l, ends: l.to })),
		back: model.links.filter((l) => l.to.includes(kind.id) && !l.from.includes(kind.id)).map((l) => ({ ...l, ends: l.from }))
	});
	const actions = $derived(model.actions.filter((a) => kind.actions.includes(a.name)));
	const sources = { record: 'stored', found: 'inferred', inventory: 'snapshot', confirmed: 'you confirm it' };
	const lastEdited = $derived(table?.latestChange ? table.latestChange.slice(0, 10) : null);
</script>

{#snippet ends(name: string, list: ((typeof links)['out'][number])[])}
	{#if list.length}
		<h3>{name}</h3>
		<ul role="list" data-sveltekit-reset="false">
			{#each list as l (l.relation + l.source + l.ends.join())}
				<li>
					<span class="muted small">{l.label} · {sources[l.source]}{l.explore ? '' : ' · outside Explore'}</span><br />
					{#each l.ends as end, i (end)}{i ? ', ' : ''}<a href="/atlas/data?kind={end}">{titles.get(end)}</a>{/each}
					{#if l.fields.length}<p class="small muted">{l.fields.join(' · ')}</p>{/if}
				</li>
			{/each}
		</ul>
	{/if}
{/snippet}

<p>{kind.summary}</p>
{#if table}
	<p class="meta small">
		<span class="tag">{table.owner === 'app' ? 'App owns' : table.owner === 'vault' ? 'Vault owns' : 'Stored'}</span>
		<span class="muted">{counted(table.rows, 'record')}{#if lastEdited} · edited {lastEdited}{/if}</span>
	</p>
{/if}
{#if !kind.records}<p class="muted small">It comes from a plan, a scan or an inventory, so nobody fills it in here.</p>{/if}
{#if broken > 0}
	<details class="broken">
		<summary class="small">{counted(broken, 'unresolved link')} in stored fields</summary>
		{#if brokenRefs.length > 0}
			<ul role="list" class="small">
				{#each brokenRefs as ref (`${ref.kind}:${ref.id}:${ref.field}:${ref.missingId}`)}
					<li>
						<a href={ref.href}>{ref.name}</a>
						<span class="muted"> · {ref.field} → <code>{ref.missingId}</code></span>
					</li>
				{/each}
			</ul>
		{/if}
	</details>
{/if}
<div class="jumps">
	{#if listHref}<a class="button small" href={listHref}>Browse list</a>{/if}
	<a class="button small" href="/explore?scope={exploreScope}">Open in Explore</a>
	{#if table}<a class="button quiet small" href="/atlas/data?view=tables&at={table.id}">Table</a>{/if}
</div>

{#if actions.length}
	<h3>What can be done <span class="muted number">{actions.length}</span></h3>
	<ul class="actions" role="list">
		{#each actions as a (a.name)}
			<li>
				<details>
					<summary>{a.label}</summary>
					<p class="small">{a.summary}</p>
					<p class="muted small">
						{#if a.takesFields}Takes any of the fields below.{:else if a.params.length}Takes {a.params.map((p) => p.label.toLowerCase() + (p.required ? '' : ' (optional)')).join(' and ')}.{:else}Takes nothing else.{/if}
						{a.reversible ? 'Undo takes it back.' : 'Undo cannot take it back.'}
					</p>
					<p class="muted small"><code>POST {kind.address}/{a.name}</code></p>
				</details>
			</li>
		{/each}
	</ul>
{/if}
{@render ends('Points to', links.out)}
{@render ends('Used by', links.back)}
{#if kind.fields.length}
	<h3>What can be filled in <span class="muted number">{kind.fields.length}</span></h3>
	<ul class="fields" role="list">
		{#each kind.fields as f (f.name)}
			<li><span>{f.label}</span><span class="muted small">{f.type}</span></li>
		{/each}
	</ul>
{/if}
<p><a href="/atlas/data" data-sveltekit-reset="false">Show all kinds</a></p>

<style>
	.meta,
	.jumps {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
		margin-top: 0.75rem;
	}
	.broken {
		margin-top: 0.75rem;
		border-top: 1px solid var(--line);
	}
	.broken summary {
		color: var(--warn);
	}
	h3,
	p {
		margin-top: 0.5rem;
	}
	.actions li {
		padding-block: 0;
		border-top: 1px solid var(--line);
	}
	summary {
		display: flex;
		align-items: center;
		min-height: var(--target);
		font-weight: 550;
		cursor: pointer;
	}
	details[open] {
		padding-bottom: 0.625rem;
	}
	details p {
		margin-top: 0.125rem;
	}
	code {
		overflow-wrap: anywhere;
	}
</style>
