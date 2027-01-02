<script lang="ts">
	import { untrack } from 'svelte';
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import type { FormField } from '#lib/server/records/pages.js';
	import Filters from '#lib/ui/Filters.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';
	import { PICKED, recordList, type Order, type RecordRow } from './list.js';
	import { ZONE } from '#lib/overview-time.js';
	import { dayInYear, isDate, localTime } from '#lib/trips/time.js';
	import Beside from '#lib/ui/Beside.svelte';
	import { Beside as Open } from '#lib/ui/beside.svelte.js';
	import RecordFacts, { type RecordData } from './RecordFacts.svelte';
	import RecordForm from './RecordForm.svelte';
	import Undo from './Undo.svelte';

	type Props = {
		data: {
			kind: string;
			title: string;
			one: string;
			many: string;
			all: string;
			/** The name of the order by date, when the records have a date. */
			recent: string | null;
			/** The name of the same order the other way round, when it helps. */
			oldest: string | null;
			/** The name of the order that starts with today. With it, the list opens in this order. */
			next: string | null;
			/** The name of the one filter that is not a value of a field. */
			pick: string | null;
			rows: RecordRow[];
			form: FormField[];
			editable: boolean;
		};
	};
	let { data }: Props = $props();
	const { search, get } = $derived(listQuery(page.url));
	const order: Order = $derived(data.recent && get('sort') === 'recent' ? 'recent' : data.oldest && get('sort') === 'oldest' ? 'oldest' : data.next && get('sort') !== 'name' ? 'next' : 'name');
	const today = localTime(Date.now(), ZONE).date;
	const list = $derived(recordList(data.rows, search, get('filter'), order, today));
	const beside = new Open();
	const open = $derived(data.rows.find((row) => row.id === beside.id));
	const addressOf = (row: RecordRow) => `/${data.kind}/${encodeURIComponent(row.id)}`;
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
</script>

<svelte:head><title>{data.title} · Sjel</title></svelte:head>

<div class="block" data-full>
	<div class="page-head">
		<h1>{data.title}</h1>
		{#if data.kind === 'places' || data.kind === 'people'}
			<a class="button" data-sveltekit-reload href={data.kind === 'places' ? '/explore/map' : '/explore'}>Explore</a>
		{/if}
		{#if data.editable}<button type="button" class="button primary" onclick={() => sheet?.open()}>New {data.one}</button>{/if}
	</div>
	{#if !data.editable}<p class="muted small">Read-only, because the vault still owns the {data.many}. Change them in the vault.</p>{/if}
	<Undo bind:message bind:batch />
</div>

{#if list.total}
	<Filters
		label="Search {data.many}"
		{search}
		name="filter"
		legend="Filter"
		options={[]}
		selected=""
		result="{list.rows.length} of {counted(list.total, data.one, data.many)}"
	>
		{#snippet more()}
			{#if list.options.length || list.picked}
				<select name="filter" aria-label="Filter" value={get('filter')}>
					<option value="">{data.all}</option>
					{#if data.pick && list.picked}<option value={PICKED}>{data.pick} ({list.picked})</option>{/if}
					{#each list.options as option (option.value)}<option value={option.value}>{option.label} ({option.count})</option>{/each}
				</select>
			{/if}
			{#if data.recent || data.next}
				<select name="sort" aria-label="Order" value={get('sort')}>
					{#if data.next}<option value="">{data.next}</option>{/if}
					<option value={data.next ? 'name' : ''}>Sort by name</option>
					{#if data.recent}<option value="recent">{data.recent}</option>{/if}
					{#if data.oldest}<option value="oldest">{data.oldest}</option>{/if}
				</select>
			{/if}
		{/snippet}
	</Filters>
	{#if list.rows.length}
		<Beside href={open ? addressOf(open) : ''} name={open?.name ?? ''} version={data} close={beside.close}>
		<ul class="rows columns" role="list">
			{#each list.rows as row (row.id)}
				<li class={['opens', { chosen: row.id === open?.id }]}>
					<div class="row">
						<a class="name" href={addressOf(row)} aria-current={row.id === open?.id ? 'true' : undefined} onclick={(event) => beside.pick(event, row.id)}>{row.name}</a>
						<span class="facts">
							{#if row.detail}<span>{row.detail}</span>{/if}
							{#if (data.next || order !== 'name') && row.date}<span class="number">{isDate(row.date) ? dayInYear(row.date, today) : row.date}</span>{/if}
						</span>
					</div>
				</li>
			{/each}
		</ul>
		{#snippet detail(data: RecordData)}<RecordFacts {data} />{/snippet}
		</Beside>
	{:else}
		<p class="empty">Nothing matches. <a href="/{data.kind}">Show all {data.many}</a></p>
	{/if}
{:else}
	<p class="empty">No {data.many} yet.</p>
{/if}

{#if data.editable}
	<RecordForm bind:this={sheet} kind={data.kind} one={data.one} form={data.form} saved={({ id }) => goto(`/${data.kind}/${id}`)} />
{/if}

<style>
	.rows > li {
		content-visibility: auto;
		contain-intrinsic-size: auto 3.5rem;
	}
</style>
