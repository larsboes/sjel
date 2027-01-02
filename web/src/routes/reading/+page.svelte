<script lang="ts">
	import { page } from '$app/state';
	import { goto, refreshAll, replaceState } from '$app/navigation';
	import { onMount, tick, untrack } from 'svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import DataAge from '#lib/ui/DataAge.svelte';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import { send } from '#lib/records/send.js';
	import type { ReadingGroup } from '#lib/reading.js';
	import { matcher } from '#lib/ui/filter.js';
	import Capture from './Capture.svelte';
	import Compare from './Compare.svelte';
	import type { PageData } from './$types.js';

	let { data }: { data: PageData } = $props();
	type Entry = PageData['entries'][number];
	const wide = new MediaQuery('width >= 56rem', false);
	type Status = Entry['record']['fields']['status'];
	let status = $state<Status | ''>(untrack(() => data.entries.find((r) => r.record.id === data.at)?.record.fields.status ?? 'unread'));
	let filter = $state('');
	let query = $state('');
	let adding = $state(untrack(() => !data.entries.length));
	const addingLink = $derived(adding || page.url.hash === '#new');
	let busy = $state(false);
	let message = $state('');
	let batch = $state('');
	let picked = $state<string | null>(null);
	const visible = $derived.by(() => {
		const match = matcher(query);
		return data.entries.filter(({ record: { name, fields }, group, host, match: best, area }) =>
			(!status || fields.status === status) &&
			(!filter || (filter === 'feed' ? fields.captures.some((c) => c.source === 'Feed') : filter === 'reels' || filter === 'bookmarks' ? group === filter : fields.kind === filter)) &&
			match(name, fields.url, host, fields.reason, area, best, ...fields.captures.map((c) => c.reason)));
	});
	const groups = $derived({ links: [], reels: [], bookmarks: [], ...Object.groupBy(visible, (entry) => entry.group) });
	const COLLECTIONS = [{ group: 'reels', title: 'Reels' }, { group: 'bookmarks', title: 'Bookmarks' }] as const;
	/** Both are closed at first. A search, the filter or the address of one entry opens them. */
	let opened = $state<Partial<Record<ReadingGroup, boolean>>>(untrack(() => {
		const at = data.entries.find((entry) => entry.record.id === data.at);
		return at ? { [at.group]: true } : {};
	}));
	const shown = (group: ReadingGroup) => opened[group] ?? (!!query.trim() || filter === group);
	const selected = $derived(visible.find((r) => r.record.id === (picked ?? data.at)));
	const unread = $derived(data.entries.filter((r) => r.group === 'links' && r.record.fields.status === 'unread').length);
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			adding = true;
			replaceState('', {});
			void tick().then(() => document.querySelector<HTMLElement>('#capture textarea')?.focus());
		});
	});
	onMount(() => {
		const refresh = () => void refreshAll();
		document.addEventListener('sjel-reading-saved', refresh);
		return () => document.removeEventListener('sjel-reading-saved', refresh);
	});
	async function toggleCapture(open: boolean) {
		adding = open;
		if (page.url.hash === '#new') await goto(page.url.pathname + page.url.search, { replace: true, reset: false });
	}
	function saved(text: string, receipt: string, id: string, complete: boolean) {
		if (complete) void toggleCapture(false);
		message = text;
		batch = receipt;
		const found = data.entries.find((r) => r.record.id === id);
		if (found) {
			status = found.record.fields.status;
			query = filter = '';
			picked = id;
		}
	}
	async function update(entry: Entry, next: Status) {
		if (busy) return;
		busy = true;
		const { id, revision } = entry.record;
		const answer = await send<{ batch: string }>('PATCH', '/api/records/reading/' + encodeURIComponent(id), { revision, values: { status: next } });
		batch = '';
		if ('problem' in answer) message = answer.problem;
		else {
			message = next === 'kept' ? 'Kept in Reading.' : next === 'unread' ? 'Back in Unread.' : 'Dismissed.';
			batch = answer.done.batch;
		}
		busy = false;
		await refreshAll();
	}
</script>

<svelte:head><title>Reading · Sjel</title></svelte:head>
<div class="block" data-wide>
	<div class="page-head">
		<h1>Reading</h1>
		<button class="button quiet" disabled={busy} onclick={() => refreshAll()}>Refresh</button>
		<button class="button" aria-expanded={addingLink} aria-controls="capture" onclick={() => toggleCapture(!addingLink)}>{addingLink ? 'Close' : 'Add links'}</button>
	</div>
	<div id="capture" hidden={!addingLink}>
		<Capture keys={data.entries.map((e) => e.record.fields.key)} {saved} />
	</div>
	<Undo bind:message bind:batch />
	{#if data.entries.length}
		<search>
			<div class="field"><label for="reading-query">Search links and tools</label>
				<input class="input" type="search" name="q" id="reading-query" bind:value={query} /></div>
			<div class="field"><label for="state">Show</label>
				<select class="input" name="state" id="state" bind:value={status}>
					<option value="unread">Unread ({unread})</option><option value="kept">Kept</option>
					<option value="dismissed">Dismissed</option><option value="">All</option>
				</select></div>
			<div class="field"><label for="kind">Kind</label>
				<select class="input" name="kind" id="kind" bind:value={filter}>
					<option value="">All links</option><option value="tool">Tools</option><option value="paper">Papers</option>
					<option value="article">Articles</option><option value="feed">Feeds</option>
					<option value="reels">Reels</option><option value="bookmarks">Bookmarks</option>
				</select></div>
		</search>
	{/if}
</div>

{#snippet row(entry: Entry)}
	{const { id, name, fields } = $derived(entry.record)}
	{const current = $derived(entry === selected)}
	<li class={['block', { current }]}>
		<div class="pick block">
			<span class="facts">{fields.kind === 'tool' ? 'GitHub' : fields.kind === 'reel' ? 'Reel' : entry.host} · {fields.source} · {entry.age}{!status ? ' · ' + fields.status : ''}</span>
			<strong><a href={fields.url} rel="noreferrer" target="_blank">{name}</a></strong>
			{#if fields.reason}<span class="small">{fields.reason}</span>{/if}
			{#if entry.match}<span class="small hint">{entry.connected ? 'Connected' : entry.known ? 'In inventory' : 'Compare with'} · {entry.match}{entry.area ? ' · ' + entry.area : ''}</span>{/if}
		</div>
		<div class="choices">
			{#if fields.status !== 'dismissed'}<button class="button" aria-expanded={current} onclick={() => picked = current ? '' : id}>{current ? 'Close' : entry.loose ? 'Details' : 'Compare'}</button>{/if}
			{#if fields.status !== 'kept'}<button class="button quiet" disabled={busy} onclick={() => update(entry, 'kept')}>Keep</button>{/if}
			{#if fields.status !== 'unread'}<button class="button quiet" disabled={busy} onclick={() => update(entry, 'unread')}>Unread</button>{/if}
			{#if fields.status !== 'dismissed'}<button class="button quiet" disabled={busy} onclick={() => update(entry, 'dismissed')}>Dismiss</button>{/if}
		</div>
		{#if current && !wide.current}
			<div class="detail">
				<Compare {entry} options={data.options} against={data.at === id ? data.against : ''} />
				{#if data.ontology && data.at === id}
					<OntologyTrail context={data.ontology} />
				{:else if !entry.loose}
					<p class="small"><a href="/reading?at={encodeURIComponent(id)}">Connections &amp; history</a> · <a data-sveltekit-reload href="/explore?scope=All&at=reading:{encodeURIComponent(id)}">Open in Explore</a></p>
				{/if}
			</div>
		{/if}
	</li>
{/snippet}

{#if visible.length}
	<div class={['reading', { split: selected }]} data-wide>
		<div class="block">
			{#if groups.links.length}<ul class="rows" role="list">{#each groups.links as entry (entry.record.id)}{@render row(entry)}{/each}</ul>{/if}
			{#each COLLECTIONS as { group, title } (group)}
				{#if groups[group].length}
					<details class="collection" open={shown(group)}>
						<!-- The toggle event also comes when a search opens the group, so only a click counts. -->
						<summary onclick={(event) => { event.preventDefault(); opened[group] = !shown(group); }}>{title} <span class="muted number">{groups[group].length}</span></summary>
						{#if shown(group)}<ul class="rows" role="list">{#each groups[group] as entry (entry.record.id)}{@render row(entry)}{/each}</ul>{/if}
					</details>
				{/if}
			{/each}
		</div>
		{#if selected && wide.current}
			<div class="detail panel">
				{#key selected.record.id}
					<Compare entry={selected} options={data.options} against={data.at === selected.record.id ? data.against : ''} />
					{#if data.ontology && data.at === selected.record.id}
						<OntologyTrail context={data.ontology} />
					{:else if !selected.loose}
						<p class="small"><a href="/reading?at={encodeURIComponent(selected.record.id)}">Connections &amp; history</a> · <a data-sveltekit-reload href="/explore?scope=All&at=reading:{encodeURIComponent(selected.record.id)}">Open in Explore</a></p>
					{/if}
				{/key}
			</div>
		{/if}
	</div>
{:else if data.entries.length}
	<p class="empty">No links here. <button class="button quiet" onclick={() => { status = query = filter = ''; }}>Show all</button></p>
{:else}
	<p class="muted small">Share a repository, paper or article from Sjel’s share sheet, or paste its address here.</p>
{/if}
<div class="block">
	{#each data.ages as age}{#if age.state !== 'ok'}<DataAge of={age} />{/if}{/each}
	<p class="facts"><a href="/explore?scope=technology">Technology graph</a><a href="/tools">Tools</a><a href="/api/records/reading" download="reading.json">Export links</a></p>
</div>

<style>
	search { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: .75rem; }
	search > :first-child { grid-column: 1 / -1; }
	.pick { text-align: start; gap: .25rem; overflow-wrap: anywhere; min-block-size: 3rem; }
	.hint { color: var(--accent); }
	.choices { display: flex; flex-wrap: wrap; gap: .25rem; }
	.collection > summary { padding-block: .75rem; font-weight: 600; cursor: pointer; }
	.current { background: var(--glass); border-radius: var(--radius); }
	.detail { min-inline-size: 0; overflow-wrap: anywhere; }
	@media (min-width: 56rem) {
		search { grid-template-columns: minmax(0, 1fr) repeat(2, minmax(11rem, auto)); }
		search > :first-child { grid-column: auto; }
		.split { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 3fr); gap: 1rem; align-items: start; }
		.detail { position: sticky; inset-block-start: 1rem; max-block-size: 88dvh; overflow-y: auto; }
	}
</style>
