<script lang="ts">
	import { tick } from 'svelte';
	import { flip } from 'svelte/animate';
	import { prefersReducedMotion } from 'svelte/motion';
	import { alternativesOf, mainItems } from '../apply.js';
	import { betweenItems, continuingStays, nightsWithoutStay, nightText } from '../insights.js';
	import { ownKind } from '../custom.js';
	import { blankItem, itemAt, nameOf, type Day, type Item, type Place } from '../model.js';
	import { formatMoney } from '../money.js';
	import { formatDuration, longDay, zoneName } from '../time.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import { parseQuick } from './quick.js';
	import type { Planner } from './planner.svelte.js';

	type Props = {
		planner: Planner;
		day: Day;
		selected: string | undefined;
		onselect: (id: string) => void;
		oncompare: (id: string) => void;
		/** Where the stays of the shortlist wait for a choice. */
		stays: { href: string; count: number } | null;
	};
	let { planner, day, selected, onselect, oncompare, stays }: Props = $props();
	const uid = $props.id();

	const view = $derived(planner.view);
	const locked = $derived(planner.readonly);
	const index = $derived(view.plan.days.indexOf(day));
	const items = $derived(mainItems(day));
	const between = $derived(betweenItems(view.plan, day));
	const staying = $derived(continuingStays(view.plan, index));
	const bare = $derived(nightsWithoutStay(view.plan).includes(day));
	const { start, end } = $derived(view.plan);
	const outside = $derived(!!day.date && !!start && !!end && (day.date < start || day.date > end));
	const removable = $derived(view.plan.days.length > 1 && (!day.date || outside || day.date === start || day.date === end));

	let text = $state('');
	let found = $state.raw<Place[]>([]);
	let writesNote = $state(false);
	let list: HTMLElement;

	// Places from the vault that match the name being typed.
	$effect(() => {
		const { title } = parseQuick(text);
		if (title.length < 2) {
			found = [];
			return;
		}
		const controller = new AbortController();
		const timer = setTimeout(async () => {
			try {
				const response = await fetch(`/api/trips/places?q=${encodeURIComponent(title)}`, { signal: controller.signal });
				if (response.ok) found = (await response.json()) as Place[];
			} catch {
				// Without an answer the item gets the typed name only.
			}
		}, 180);
		return () => {
			clearTimeout(timer);
			controller.abort();
		};
	});

	async function add(place?: Place) {
		const { title, ...times } = parseQuick(text);
		if (!title && !place) return;
		const typed = text;
		text = '';
		found = [];
		const item = place ? itemAt(place, crypto.randomUUID(), view.plan, times) : blankItem(crypto.randomUUID(), view.plan, { ...times, title });
		const problem = await planner.change(`Added ${place?.name ?? title}`, [{ type: 'add_item', day_id: day.id, item }], { places: place ? [place] : [] });
		if (problem && !text) text = typed;
	}

	async function handleKey(event: KeyboardEvent, item: Item) {
		const at = items.indexOf(item);
		const by = event.key === 'ArrowUp' ? -1 : event.key === 'ArrowDown' ? 1 : 0;
		if (!by) return;
		event.preventDefault();
		if (!items[at + by]) return;
		const before = by < 0 ? items[at - 1]!.id : (items[at + 2]?.id ?? null);
		void planner.change(`Moved ${nameOf(item, view.places)} to position ${at + by + 1}`, [{ type: 'move_item', item_id: item.id, day_id: day.id, before }]);
		await tick();
		const handle = list.querySelector<HTMLElement>(`[data-item="${CSS.escape(item.id)}"] [data-handle]`);
		handle?.focus();
		handle?.scrollIntoView({ block: 'nearest' });
	}

	const detail = (item: Item): string =>
		[
			item.kind === 'transport' ? [item.location, item.destination].filter(Boolean).join(' → ') : item.location,
			item.kind === 'stay' && item.end_days ? `${item.end_days} ${item.end_days === 1 ? 'night' : 'nights'}` : '',
			item.minutes !== null && !item.end_time ? formatDuration(item.minutes * 60_000) : '',
			item.title && item.place_id !== null ? view.places[item.place_id]?.name : '',
			item.timezone && item.timezone !== view.plan.timezone ? `${zoneName(item.timezone)} time` : ''
		]
			.filter(Boolean)
			.join(' · ');
	const ends = (item: Item) =>
		item.end_time && item.kind !== 'stay' ? `${item.end_time}${item.end_days ? ` ${item.end_days > 0 ? '+' : '−'}${Math.abs(item.end_days)}` : ''}` : '';
	const saveDay = (changes: Partial<Pick<Day, 'title' | 'notes'>>) => {
		const { id } = day;
		return planner.change('Saved', [{ type: 'update_day', day_id: id, changes }], { quiet: true });
	};
</script>

{#snippet staysAt(stay: (typeof staying)[number])}
	{const { item } = $derived(stay)}
	<button type="button" class="staying" onclick={() => onselect(item.id)}>
		<Icon name={ownKind(view.plan, item)?.icon ?? 'stay'} />
		<span>{nameOf(item, view.places)}</span>
		<span class="muted">{nightText(stay)}</span>
	</button>
{/snippet}

<div class="panel day">
	<header>
		<div class="name">
			<h2 class={{ over: day.title }}>{day.date ? longDay(day.date) : `Day ${index + 1}`}</h2>
			{#if !locked || day.title}
				{#key day.id}
					<div class={day.title ? 'title' : 'sub'}><Field label="Title of the day" hideLabel plain readonly={locked} value={day.title} onsave={(title) => saveDay({ title })} input={{ placeholder: 'Add a title' }} /></div>
				{/key}
			{/if}
		</div>
		{#if outside}<p class="notice small">This day is outside the dates of the trip. Its plan is kept.</p>{/if}
	</header>

	{#each staying.filter((s) => s.night > s.item.end_days) as stay (stay.item.id)}{@render staysAt(stay)}{/each}

	<ul class="items" role="list" data-items bind:this={list}>
		{#each items as item (item.id)}
			{const gap = $derived(between.get(item.id))}
			{const own = $derived(ownKind(view.plan, item))}
			{const options = $derived(alternativesOf(day, item.id).length)}
			<li data-item={item.id} class={{ selected: item.id === selected }} animate:flip={{ duration: prefersReducedMotion.current ? 0 : 200 }}>
				{#if gap}<p class={['gap', gap.kind]}>{gap.text}</p>{/if}
				<div class="item">
					<span class="time">{item.time ?? ''}{#if ends(item)}<span class="end"><span class="visually-hidden">to </span>{ends(item)}</span>{/if}</span>
					{#if own}<Icon name={own.icon} />{:else if item.kind === 'activity'}<span class="dot"></span>{:else}<Icon name={item.kind} />{/if}
					<button type="button" class="open" aria-pressed={item.id === selected} onclick={() => onselect(item.id)}>
						<span class="what">{nameOf(item, view.places)}</span>
						{#if detail(item)}<span class="muted small">{detail(item)}</span>{/if}
					</button>
					<span class="cost">
						{#if item.cost_minor !== null}{formatMoney(item.cost_minor, item.currency)}{/if}
						{#if item.state === 'confirmed'}<span class="sure"><Icon name="check" /><span class="visually-hidden">Confirmed</span></span>{/if}
					</span>
					{#if !locked}
						<button type="button" class="handle" data-handle aria-label="Move {nameOf(item, view.places)}" aria-describedby="{uid}-move" onkeydown={(e) => handleKey(e, item)}>
							<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 7h.01M15 7h.01M9 12h.01M15 12h.01M9 17h.01M15 17h.01" /></svg>
						</button>
					{/if}
				</div>
				{#if options}
					<button type="button" class="options" onclick={() => oncompare(item.id)}>{options + 1} options<Icon name="right" /></button>
				{/if}
			</li>
		{/each}
	</ul>
	{#each staying.filter((s) => s.night <= s.item.end_days) as stay (stay.item.id)}{@render staysAt(stay)}{/each}
	{#if bare && stays}<a class="bare" href={stays.href}><Icon name="stay" />No stay for this night<span>{stays.count} on the shortlist<Icon name="right" /></span></a>
	{:else if bare}<p class="bare"><Icon name="stay" />No stay for this night</p>{/if}
	{#if !items.length && !day.notes}<p class="nothing muted">Nothing planned.</p>{/if}
	<p id="{uid}-move" hidden>Drag it, or press the up and down arrow keys. The details of the item move it to another day.</p>

	{#if !locked}
		<form class="add" onsubmit={(e) => { e.preventDefault(); void add(); }}>
			<Icon name="plus" />
			<label class="visually-hidden" for="{uid}-add">Add an item</label>
			<input id="{uid}-add" bind:value={text} maxlength="200" autocomplete="off" enterkeyhint="done" placeholder="Add, such as 10:30 Museum" aria-describedby="{uid}-found" />
			{#if text.trim()}<button class="button primary">Add</button>{/if}
		</form>
		<div id="{uid}-found">
			{#if found.length}
				<p class="visually-hidden" role="status">{found.length} saved places match</p>
				<ul class="found" role="list">
					{#each found as place (place.id)}
						<li><button type="button" onclick={() => add(place)}><span>{place.name}</span><span class="muted small">{place.kind || 'Saved place'}</span></button></li>
					{/each}
				</ul>
			{/if}
		</div>
	{/if}

	{#if day.notes && !writesNote}
		<section class="block note">
			<div class="between"><h3>Note</h3>{#if !locked}<button type="button" class="button quiet" onclick={() => (writesNote = true)}>Edit</button>{/if}</div>
			<NoteText of={day.notes} />
		</section>
	{:else if writesNote && !locked}
		{#key day.id}
			<Field label="Note" long value={day.notes} onsave={async (notes) => { const problem = await saveDay({ notes }); if (!problem) writesNote = false; return problem; }} />
		{/key}
	{/if}

	{#if !locked}
		<p class="more">
			{#if !day.notes && !writesNote}<button type="button" class="button quiet" onclick={() => (writesNote = true)}>Add a note</button>{/if}
			{#if index > 0}<button type="button" class="button quiet" onclick={() => planner.change('Swapped with the day before', [{ type: 'move_day', day_id: day.id, to: index - 1 }])}>Swap with the day before</button>{/if}
			{#if removable}<button type="button" class="button danger" onclick={() => planner.change('Day removed', [{ type: 'remove_day', day_id: day.id }])}>Remove this day</button>{/if}
		</p>
	{/if}
</div>

<style>
	.day {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 0.75rem;
		min-width: 0;
	}
	header {
		display: grid;
		gap: 0.5rem;
	}
	.name > .title {
		margin-block: -0.375rem;
	}
	h2,
	.title {
		font-size: 1.25rem;
		font-weight: 660;
		letter-spacing: -0.022em;
	}
	/* The title of the day leads, once it has one. */
	h2.over {
		color: var(--muted);
		font-size: 0.9375rem;
		font-weight: 500;
		letter-spacing: 0;
	}
	@media (width >= 56rem) {
		h2,
		.title {
			font-size: 1.5rem;
		}
	}
	.sub {
		color: var(--muted);
	}
	.bare {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
		color: var(--warn);
		font-size: 0.9375rem;
	}
	a.bare {
		flex-wrap: wrap;
		gap: 0 0.625rem;
		text-decoration: none;
	}
	.bare span {
		display: inline-flex;
		align-items: center;
		color: var(--accent);
		font-weight: 550;
	}
	.staying {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
		padding: 0.5rem 0.75rem;
		border: 0;
		border-radius: var(--radius-small);
		background: var(--fill);
		font-size: 0.9375rem;
		text-align: start;
		cursor: pointer;
	}
	.staying > :nth-child(3) {
		margin-left: auto;
		white-space: nowrap;
	}
	.items {
		position: relative;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		margin-inline: -0.5rem;
		container-type: inline-size;
	}
	.items::after {
		content: '';
		position: absolute;
		inset: var(--drop, 0) 0.5rem auto;
		height: 2px;
		margin-top: -1px;
		border-radius: 1px;
		background: var(--accent);
		opacity: 0;
		pointer-events: none;
	}
	.items:global(.drops)::after {
		opacity: 1;
	}
	li {
		position: relative;
		border-radius: var(--radius);
	}
	.item {
		display: grid;
		grid-template-columns: 2.875rem 1.25rem minmax(0, 1fr) auto auto;
		align-items: center;
		gap: 0 0.625rem;
		min-height: 3.75rem;
		padding: 0.5rem 0 0.5rem 0.5rem;
		border-radius: var(--radius);
	}
	.item > :global(svg) {
		color: var(--muted);
	}
	/* Large text: the time and the cost get lines of their own. */
	@container (width < 14rem) {
		.item {
			grid-template-columns: 1.25rem minmax(0, 1fr) auto;
		}
		.item > :is(.time, .cost) {
			grid-column: 2;
		}
		.item > :is(:global(svg), .dot) {
			grid-column: 1;
		}
		.item > .handle {
			grid-area: 1 / 3 / span 3;
		}
	}
	.dot {
		justify-self: center;
		width: 0.4375rem;
		height: 0.4375rem;
		border-radius: 50%;
		background: var(--control-line);
	}
	.selected .item {
		background: var(--accent-soft);
	}
	.selected .item > :global(svg) {
		color: var(--accent);
	}
	.time {
		display: grid;
		font-weight: 550;
		font-variant-numeric: tabular-nums;
		line-height: 1.3;
	}
	.end {
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 400;
		white-space: nowrap;
	}
	.open {
		display: grid;
		min-width: 0;
		padding: 0;
		border: 0;
		background: none;
		text-align: start;
		line-height: 1.35;
		cursor: pointer;
	}
	.open::after {
		content: '';
		position: absolute;
		inset: 0;
		border-radius: var(--radius);
	}
	.open:focus-visible {
		outline: none;
	}
	.open:focus-visible::after {
		outline: 2px solid var(--accent);
		outline-offset: -2px;
	}
	.what {
		font-weight: 550;
		overflow-wrap: anywhere;
	}
	.cost {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		font-size: 0.9375rem;
		font-variant-numeric: tabular-nums;
	}
	.sure {
		display: flex;
		color: var(--accent);
	}
	.sure :global(svg) {
		width: 1.125rem;
		height: 1.125rem;
	}
	.handle {
		position: relative;
		z-index: 1;
		display: grid;
		place-items: center;
		width: 2.25rem;
		height: 2.75rem;
		padding: 0;
		border: 0;
		border-radius: var(--radius-small);
		background: none;
		color: var(--muted);
		cursor: grab;
		touch-action: none;
		-webkit-user-select: none;
		user-select: none;
	}
	.handle svg {
		width: 1.25rem;
		height: 1.25rem;
		stroke: currentColor;
		stroke-width: 2.5;
		stroke-linecap: round;
	}
	.gap {
		padding: 0.125rem 0.5rem 0.125rem 5.875rem;
		color: var(--muted);
		font-size: 0.8125rem;
	}
	.gap:not(.free) {
		color: var(--warn);
		font-weight: 550;
	}
	.options {
		position: relative;
		z-index: 1;
		display: inline-flex;
		align-items: center;
		gap: 0.125rem;
		min-height: var(--target);
		margin: -0.625rem 0 0.125rem 5.375rem;
		padding: 0 0.5rem;
		border: 0;
		border-radius: var(--radius-small);
		background: none;
		color: var(--accent);
		font-size: 0.875rem;
		font-weight: 550;
		cursor: pointer;
	}
	.options :global(svg) {
		width: 1rem;
		height: 1rem;
	}
	@media (hover: hover) {
		.item:hover {
			background: color-mix(in oklab, var(--fill) 65%, transparent);
		}
		.selected .item:hover {
			background: var(--accent-soft);
		}
		.handle {
			opacity: 0;
		}
		li:hover .handle,
		li:focus-within .handle {
			opacity: 1;
		}
		.options:hover,
		.staying:hover {
			background: var(--fill-strong);
		}
	}
	/* Above the days, and see-through while it covers the one where it would land. */
	li:global(.dragged) {
		z-index: 4;
		pointer-events: none;
	}
	li:global(.dragged) .item {
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	li:global(.dragged.lands) {
		opacity: 0.45;
	}
	.nothing {
		padding: 0.5rem 0;
	}
	.add {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: 3.25rem;
		padding: 0.25rem 0.375rem 0.25rem 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
		color: var(--muted);
	}
	.add:focus-within {
		outline: 2px solid var(--accent);
		outline-offset: -1px;
		background: var(--surface);
	}
	.add input {
		flex: 1;
		min-width: 0;
		min-height: 2.75rem;
		padding: 0;
		border: 0;
		background: none;
		color: var(--text);
		font-size: 1rem;
		outline: none;
	}
	.add input::placeholder {
		color: var(--muted);
		opacity: 1;
	}
	.found button {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
		width: 100%;
		min-height: 2.75rem;
		padding: 0.5rem 0.875rem;
		border: 0;
		border-radius: var(--radius-small);
		background: none;
		text-align: start;
		cursor: pointer;
	}
	.found button:hover {
		background: var(--fill);
	}
	.note {
		padding-top: 0.75rem;
	}
	.between {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}
	.more {
		display: flex;
		flex-wrap: wrap;
		gap: 0.25rem;
		margin-left: -0.875rem;
	}
</style>
