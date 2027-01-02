<script lang="ts">
	import { untrack } from 'svelte';
	import { goto, refreshAll, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { connection } from '#lib/memory/browser.svelte.js';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import { send } from '#lib/records/send.js';
	import Undo from '#lib/records/Undo.svelte';
	import { gearList } from '#lib/gear/lists.js';
	import type { Option } from '#lib/ui/filter.js';
	import Filters from '#lib/ui/Filters.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import { counted } from '#lib/ui/text.js';
	import type { PageData as ItemData } from './[id]/$types.js';
	import Beside from '#lib/ui/Beside.svelte';
	import { Beside as Open } from '#lib/ui/beside.svelte.js';
	import GearHead from './GearHead.svelte';
	import ItemFacts from './ItemFacts.svelte';

	let { data } = $props();
	/** The offline copy shows what this device saw last, and a change needs the server. */
	const editable = $derived(data.editable && !connection.lostAt);
	const query = $derived(listQuery(page.url));
	const filters = $derived({
		search: query.search,
		// Without a state in the address the page shows what is there now. `all` shows every state.
		status: query.get('state') || 'owned',
		kind: query.get('kind'),
		room: query.get('room'),
		shelf: query.get('shelf')
	});
	const grouping = $derived(['kind', 'none'].includes(query.get('group')) ? query.get('group') : 'room');
	const wantsGrid = $derived(query.get('view') === 'grid');
	const list = $derived.by(() => {
		const { status } = filters;
		const found = gearList(data.items, { ...filters, status: status === 'all' ? '' : status }, grouping, (id) => data.pictures[id] ?? '');
		// Wishes have their own page. An address with them still works, and then the choice shows it.
		const statuses = found.statuses
			.filter((s) => s.value !== 'wishlist' || status === 'wishlist')
			.map((s) => ({ ...s, value: s.value || 'all' }));
		return { ...found, statuses };
	});
	type Group = (typeof list.sections)[number]['groups'][number];
	/** The heading of a shelf is the shelf itself, so the list below does not repeat it. */
	const isPlain = (group: Group) => !grid && !selecting && group.title !== '' && group.rows[0]?.name === group.title;
	const pictured = $derived(list.sections.some((s) => s.groups.some((g) => g.rows.some((r) => r.picture))));
	const grid = $derived(wantsGrid && pictured);

	/** A longer list gets several columns. */
	const MANY = 8;
	const beside = new Open();
	const shown = $derived(data.items.find((item) => item.id === beside.id));
	const addressOf = (id: string) => `/gear/${encodeURIComponent(id)}`;

	/** The filters that are on, each with the name it has in its menu. */
	const active = $derived(
		(
			[
				['state', filters.status === 'owned' ? '' : filters.status, list.statuses],
				['room', filters.room, list.rooms],
				['shelf', filters.shelf, list.shelves],
				['kind', filters.kind, list.kinds]
			] as const
		).flatMap(([name, value, options]) => {
			const label = options.find((o) => o.value.toLowerCase() === value.toLowerCase())?.label ?? value;
			return value ? [{ name, label: value === 'all' ? 'Any state' : label }] : [];
		})
	);
	/** The choices, the view and Move stay folded, so the items start near the top. */
	let open = $state(false);

	function address(change: Record<string, string>): string {
		const query = new URLSearchParams(page.url.search);
		for (const [name, value] of Object.entries(change)) {
			if (value) query.set(name, value);
			else query.delete(name);
		}
		return `?${query}`;
	}

	// Moving several items at once.
	let selecting = $state(false);
	let selected = $state<Record<string, boolean>>({});
	let place = $state('room');
	let target = $state('');
	/** Without its own room an item is where its shelf is. */
	let followShelf = $state(true);
	const shelfRoom = $derived(
		place === 'shelf'
			? (list.places.shelves.find((s) => s.name.toLowerCase() === target.trim().toLowerCase())?.room ?? '')
			: ''
	);
	let busy = $state(false);
	const deleted = $derived(page.state.deleted);
	let message = $derived(deleted ? `Deleted “${deleted.name}”.` : '');
	let batch = $derived(deleted?.batch ?? '');
	let sheet = $state<ReturnType<typeof RecordForm>>();
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			sheet?.open();
			replaceState('', {});
		});
	});
	const rows = $derived(list.sections.flatMap((s) => s.groups.flatMap((g) => g.rows)));
	const chosen = $derived(rows.filter((r) => selected[r.id]));

	function stop() {
		selecting = false;
		selected = {};
		target = '';
	}
	async function move(event: SubmitEvent) {
		event.preventDefault();
		if (!chosen.length || busy) return;
		busy = true;
		const values = { [place === 'room' ? 'location' : 'container']: target, ...(shelfRoom && followShelf ? { location: '' } : {}) };
		const answer = await send<{ batch: string; changed: number }>('PATCH', '/api/records/items', {
			edits: chosen.map(({ id, revision }) => ({ id, revision, values }))
		});
		busy = false;
		if ('problem' in answer) {
			message = answer.problem;
			batch = '';
			if (answer.stale) await refreshAll();
			return;
		}
		batch = answer.done.batch;
		message = answer.done.changed
			? target
				? `${counted(answer.done.changed, 'item')} moved to ${target}.`
				: `${counted(answer.done.changed, 'item')} without a ${place} now.`
			: 'The items were already there.';
		stop();
		await refreshAll();
	}
</script>

{#snippet pick(name: string, label: string, all: string, options: Option[], value: string)}
	<select {name} aria-label={label} {value} class={{ on: value }}>
		<option value="">{all}</option>
		{#each options as option (option.value)}
			<option value={option.value}>{option.label} ({option.count})</option>
		{/each}
	</select>
{/snippet}

{#snippet heading(group: Group)}
	{#if isPlain(group)}
		<h3>
			<a href={addressOf(group.rows[0]!.id)} onclick={(event) => beside.pick(event, group.rows[0]!.id)}>{group.title}</a>
			<span>{group.rows[0]!.detail}</span>
		</h3>
	{:else if group.title}<h3>{group.title}</h3>{/if}
{/snippet}

<GearHead full title="Items" editable={data.editable}>
	{#if editable}<button type="button" class="button primary icon" aria-label="New item" onclick={() => sheet?.open()}><Icon name="plus" /></button>{/if}
</GearHead>

{#if list.total}
	<Filters
		label="Search gear"
		search={filters.search}
		name="state"
		legend="State"
		options={[]}
		selected={filters.status}
		tight
		narrowed={!!filters.search || active.length > 0}
		result="{list.count} of {counted(list.total, 'item')}"
	>
		{#snippet more()}
			<button type="button" class="button" aria-expanded={open} aria-controls="gear-filters" onclick={() => (open = !open)}>
				Filter
			</button>
			<div id="gear-filters" class={{ open }}>
				<select name="state" aria-label="State" value={filters.status}>
					{#each list.statuses as option (option.value)}
						<option value={option.value}>{option.value === 'all' ? 'Any state' : option.label} ({option.count})</option>
					{/each}
				</select>
				{@render pick('room', 'Room', 'All rooms', list.rooms, filters.room)}
				{@render pick('shelf', 'Shelf', 'All shelves', list.shelves, filters.shelf)}
				{@render pick('kind', 'Kind', 'All kinds', list.kinds, filters.kind)}
				<select name="group" aria-label="Group" value={grouping}>
					<option value="room">Group by room</option>
					<option value="kind">Group by kind</option>
					<option value="none">Sort by name</option>
				</select>
				{#if pictured}
					<span class="segments" role="group" aria-label="View">
						{#each [['', 'List'], ['grid', 'Pictures']] as const as [view, label] (view)}
							<a
								href={address({ view })}
								data-sveltekit-reset="false"
								aria-current={(view === 'grid') === grid ? 'true' : undefined}>{label}</a
							>
						{/each}
					</span>
				{/if}
				{#if editable && list.count && !selecting}
					<button type="button" class="button quiet" onclick={() => { selecting = true; open = false; }}>Move items…</button>
				{/if}
			</div>
			{#if wantsGrid}<input type="hidden" name="view" value="grid" />{/if}
		{/snippet}
	</Filters>
	{#if active.length}
		<ul class="active" role="list" aria-label="Active filters">
			{#each active as { name, label } (name)}
				<li>
					<a href={address({ [name]: '' })} data-sveltekit-reset="false" aria-label="Remove the filter {label}">
						{label}
						<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="m7 7 10 10M17 7 7 17" /></svg>
					</a>
				</li>
			{/each}
		</ul>
	{/if}
	<Undo bind:message bind:batch />

	<Beside href={shown ? addressOf(shown.id) : ''} name={shown?.name ?? ''} version={data} close={beside.close}>
	<div class="space"><div class={{ rooms: !grid }}>
	{#each list.sections as section (section.title)}
		<section class={['block', { two: section.groups.length === 2, all: section.groups.length > 2 || section.groups[0]!.rows.length > MANY }]} aria-label={section.title || 'Items'}>
			{#if section.title}
				<h2>{section.title} <span class="count">{section.count}</span></h2>
			{/if}
			<div class={{ shelves: !grid && section.groups.length > 1 }}>
			{#each section.groups as group (group.title)}
				{const thumbs = $derived(!grid && group.rows.some((row) => row.picture))}
				<div class="group">
				{@render heading(group)}
				<ul class={grid ? 'grid' : ['rows', { columns: section.groups.length === 1 && group.rows.length > MANY }]} role="list">
					{#each isPlain(group) ? group.rows.slice(1) : group.rows as item (item.id)}
						<li class={{ opens: !selecting, choose: selecting, thumbs, chosen: item.id === shown?.id }}>
							{#if grid || thumbs}
								{#if item.picture}
									<img src={item.picture} alt="" loading="lazy" decoding="async" />
								{:else}
									<span class="blank" aria-hidden="true">{item.name.charAt(0)}</span>
								{/if}
							{/if}
							<div class="row">
								{#if selecting}
									<label class="name">
										<input type="checkbox" bind:checked={selected[item.id]} />
										{item.name}
									</label>
								{:else}
									<a class="name" href={addressOf(item.id)} aria-current={item.id === shown?.id ? 'true' : undefined} onclick={(event) => beside.pick(event, item.id)}>{item.name}</a>
								{/if}
								<span class="facts">
									{#if filters.status === 'all' && item.status !== 'owned'}<span class="tag">{item.status}</span>{/if}
									<span>{item.detail}</span>
								</span>
							</div>
						</li>
					{/each}
				</ul>
				</div>
			{/each}
			</div>
		</section>
	{:else}
		<p class="empty">No item matches. <a href="/gear?state=all">Show all items</a></p>
	{/each}
	</div></div>
	{#snippet detail(data: ItemData)}<ItemFacts {data} narrow />{/snippet}
	</Beside>

	{#if selecting}
		<form class="mover" onsubmit={move} aria-label="Move items">
			<p class="number" role="status">{counted(chosen.length, 'item')} selected</p>
			<select class="input" aria-label="Move to a room or a shelf" bind:value={place} onchange={() => (target = '')}>
				<option value="room">Room</option>
				<option value="shelf">Shelf</option>
			</select>
			<input
				class="input"
				list="places"
				aria-label="Name of the {place}"
				placeholder="Name, or empty for none"
				autocomplete="off"
				bind:value={target}
			/>
			<datalist id="places">
				{#each place === 'room' ? list.places.rooms : list.places.shelves.map((s) => s.name) as name (name)}<option value={name}></option>{/each}
			</datalist>
			{#if shelfRoom}
				<label class="follow"><input type="checkbox" bind:checked={followShelf} />Also move to {shelfRoom}</label>
			{/if}
			<button class="button primary" disabled={!chosen.length || busy}>
				{target.trim() ? 'Move' : `Remove ${place}`}
			</button>
			<button type="button" class="button" onclick={stop}>Cancel</button>
		</form>
	{/if}
{:else}
	<p class="empty">No items yet. They arrive with the first import of the records.</p>
{/if}

{#if data.editable}
	<RecordForm bind:this={sheet} kind="items" one="item" form={data.form} saved={({ id }) => goto(`/gear/${id}`)} />
{/if}

<style>
	select.on {
		border-color: var(--accent);
		color: var(--accent);
	}
	h3 {
		margin-top: 0.75rem;
		color: var(--muted);
		font-size: 0.875rem;
	}
	h3:has(a) {
		display: flex;
		justify-content: space-between;
		gap: 1rem;
	}
	h3 a {
		color: inherit;
	}
	h3 span {
		font-weight: 400;
		font-variant-numeric: tabular-nums;
	}
	#gear-filters {
		display: none;
		flex: 1 0 100%;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	#gear-filters.open {
		display: flex;
	}
	@media (scripting: none) {
		#gear-filters {
			display: flex;
		}
	}
	.active {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: -1.25rem;
	}
	.active a {
		display: inline-flex;
		align-items: center;
		gap: 0.25rem;
		min-height: var(--target);
		padding: 0 0.625rem 0 0.875rem;
		border-radius: 2rem;
		background: var(--accent-soft);
		font-size: 0.875rem;
		font-weight: 550;
		text-decoration: none;
	}
	.active .icon {
		width: 1rem;
		height: 1rem;
	}
	section {
		content-visibility: auto;
		contain-intrinsic-size: auto 30rem;
		/* The containment would cut the shadow of the lists. */
		margin: -0.5rem;
		padding: 0.5rem;
	}
	.choose .row {
		align-items: center;
	}
	.choose label {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: var(--target);
		margin-block: -0.5rem;
		cursor: pointer;
	}
	input[type='checkbox'] {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}

	.grid {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(9.5rem, 45%), 1fr));
		gap: 1.25rem 1rem;
	}
	.grid li {
		position: relative;
		min-width: 0;
	}
	.grid :is(img, .blank) {
		display: block;
		width: 100%;
		aspect-ratio: 1;
		margin-bottom: 0.5rem;
		border-radius: var(--radius);
		object-fit: cover;
	}
	/* Quiet, so the real pictures lead. */
	.blank {
		display: grid;
		place-items: center;
		background: var(--fill);
		color: var(--muted);
		font-weight: 600;
	}
	.grid .blank {
		display: grid;
		font-size: 2rem;
	}
	.thumbs {
		display: flex;
		align-items: center;
		gap: 0.75rem;
	}
	.thumbs .row {
		flex: 1;
	}
	.thumbs > :is(img, .blank) {
		flex: none;
		width: 2.75rem;
		height: 2.75rem;
		margin-block: -0.375rem;
		border-radius: var(--radius-small);
		object-fit: cover;
	}
	.group {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.5rem;
	}
	/* Small rooms share a line. A room gets the width of its shelves. */
	.space {
		container-type: inline-size;
	}
	.space > div {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-items: start;
		gap: 2rem 1.25rem;
	}
	@container (width >= 40rem) {
		.space > .rooms {
			grid-template-columns: repeat(auto-fill, minmax(19rem, 1fr));
			grid-auto-flow: dense;
		}
		.rooms > .two {
			grid-column: span 2;
		}
		.rooms > :is(.all, .empty) {
			grid-column: 1 / -1;
		}
	}
	/* The shelves of a room stand beside each other, each as long as what it holds. */
	.shelves {
		columns: 18rem;
		column-gap: 1.25rem;
	}
	.shelves .group {
		break-inside: avoid;
		padding: 0.0625rem 0.0625rem 1rem;
	}
	.grid .row {
		display: grid;
	}
	.grid a.name::after {
		content: '';
		position: absolute;
		inset: 0;
		border-radius: var(--radius);
	}
	.grid a.name:focus-visible {
		outline: none;
	}
	.grid a.name:focus-visible::after {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}

	.mover {
		position: sticky;
		z-index: 1;
		bottom: calc(var(--bar, 0px) + 0.75rem);
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
		padding: 0.75rem;
		border-radius: var(--radius);
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	.mover p {
		flex: 1 0 100%;
		font-size: 0.875rem;
	}
	.mover .follow {
		display: flex;
		flex: 1 0 100%;
		align-items: center;
		gap: 0.5rem;
		min-height: var(--target);
	}
	.mover select {
		width: auto;
	}
	.mover .input:not(select) {
		flex: 1 1 9rem;
		width: auto;
	}
</style>
