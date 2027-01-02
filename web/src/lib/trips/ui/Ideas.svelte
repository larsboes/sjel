<script lang="ts">
	import { untrack } from 'svelte';
	import { page } from '$app/state';
	import { OPTION_LIKE, optionKindName, shortlistKinds } from '../custom.js';
	import type { Option, OptionKind } from '../model.js';
	import { ageOf, hostOf, isPlanned, nightsOf, parseOption, priceText } from '../options.js';
	import { formatDuration, formatRange } from '../time.js';
	import { counted } from '../../ui/text.js';
	import CompareOptions from './CompareOptions.svelte';
	import Icon from './Icon.svelte';
	import OptionDetails from './OptionDetails.svelte';
	import type { Planner } from './planner.svelte.js';
	import OwnKindForm from './OwnKindForm.svelte';
	import Questions from './Questions.svelte';
	import Sheet from './Sheet.svelte';
	import When from './When.svelte';

	let { planner, today, onopen }: { planner: Planner; today: string; onopen: (id: string) => void } = $props();
	const uid = $props.id();
	const plan = $derived(planner.view.plan);
	const locked = $derived(planner.readonly);

	let chosen = $state(untrack(() => page.url.searchParams.get('kind') ?? undefined));
	const kinds = $derived(shortlistKinds(plan));
	const kind = $derived(kinds.find((k) => k.id === chosen) ?? kinds.find((k) => k.options.length) ?? kinds[0]!);
	const all = $derived(kind.options);
	let form = $state<'new' | 'change'>();
	const order = { favourite: 0, idea: 1, out: 2 };
	const live = $derived(all.filter((o) => o.status !== 'out').sort((a, b) => order[a.status] - order[b.status]));
	const out = $derived(all.filter((o) => o.status === 'out'));
	let text = $state('');
	let selected = $state(untrack(() => page.url.searchParams.get('option') ?? undefined));
	const open = $derived(plan.shortlist.find((o) => o.id === selected));
	let compares = $state(false);
	/** The open entry starts with the form that puts it into the plan. */
	let chooses = $state(false);
	/** The day without a stay that led here. */
	const night = untrack(() => page.url.searchParams.get('night') ?? undefined);

	const EXAMPLES: Record<OptionKind, string> = {
		flight: 'a link, or: Direct flight €420 9 h',
		train: 'a link, or: 08:15-12:55 Express €45',
		stay: 'a link, or: Small hotel by the harbour €95',
		activity: 'a link, or: Boat tour €20 1 h',
		route: 'a name, such as: North loop'
	};
	async function add(event: SubmitEvent) {
		event.preventDefault();
		if (!text.trim()) return;
		const typed = text;
		const { own } = kind;
		const option = parseOption(typed, crypto.randomUUID(), own ? OPTION_LIKE[own.like] : (kind.id as OptionKind), plan, today);
		if (own) option.custom_kind = own.id;
		text = '';
		if (await planner.change(`Added ${option.title}`, [{ type: 'add_option', option }])) text ||= typed;
	}
	const facts = (o: Option): string[] => [
		o.stops.length ? `${counted(nightsOf(o), 'night')}, ${counted(o.stops.length, 'stop')}` : '',
		[o.location, o.destination].filter(Boolean).join(' → '),
		o.time ? [o.time, o.end_time].filter(Boolean).join(' – ') : '',
		o.minutes !== null ? formatDuration(o.minutes * 60_000) : '',
		o.price_note,
		o.url && hostOf(o.url) !== o.title ? hostOf(o.url) : ''
	].filter(Boolean);
	/** A price ages, so its day stands beside it. */
	const noted = (o: Option) => {
		if (!o.noted_on) return '';
		const day = formatRange(o.noted_on, o.noted_on);
		return ageOf(o, today).old ? `Old, from ${day}` : `Noted ${day}`;
	};
	const star = (o: Option) =>
		planner.change(o.status === 'favourite' ? 'No longer a favourite' : `Favourite: ${o.title}`, [{ type: 'update_option', option_id: o.id, changes: { status: o.status === 'favourite' ? 'idea' : 'favourite' } }]);
</script>

{#snippet list(options: Option[])}
	<ul class="rows" role="list">
		{#each options as option (option.id)}
			<li class="entry opens">
				<button type="button" class="open" onclick={() => { chooses = false; selected = option.id; }}>
					<span class="name">{option.title}</span>
					{#if facts(option).length}<span class="muted small">{facts(option).join(' · ')}</span>{/if}
					{#if isPlanned(plan, option)}<span class="small planned">In the plan</span>{/if}
				</button>
				{#if option.price_minor !== null}
					<span class="price"><span class="number">{priceText(option)}</span><span class={['small', ageOf(option, today).old ? 'old' : 'muted']}>{noted(option)}</span></span>
				{/if}
				{#if !locked && option.status !== 'out'}
					<button type="button" class="button icon star" aria-label="Favourite: {option.title}" aria-pressed={option.status === 'favourite'} onclick={() => star(option)}><Icon name="star" /></button>
				{:else if option.status === 'favourite'}<span class="visually-hidden">Favourite</span>{/if}
			</li>
		{/each}
	</ul>
{/snippet}

<div class="ideas">
	<div class="side"><When {planner} /></div>

	<section id="shortlist" class="block shortlist">
		<div class="between">
			<h2>Shortlist</h2>
			{#if live.length > 1}<button type="button" class="button quiet" onclick={() => (compares = true)}>Compare</button>{/if}
		</div>
		<fieldset class="kinds">
			<legend class="visually-hidden">Kind</legend>
			{#snippet chip({ id, label, own, options }: (typeof kinds)[number])}
				<label><input type="radio" name="{uid}-kind" checked={kind.id === id} onchange={() => { chosen = id; form = undefined; }} />{#if own}<Icon name={own.icon} />{/if}{label}{#if options.length}<span class="number count">{options.length}</span>{/if}</label>
			{/snippet}
			{#each kinds.slice(0, -1) as kind (kind.id)}{@render chip(kind)}{/each}
			<!-- The button never stands alone on a line. -->
			<span class="last">
				{@render chip(kinds.at(-1)!)}
				{#if !locked}<button type="button" class="button icon" aria-label="Add an own kind" aria-expanded={form === 'new'} onclick={() => (form = form === 'new' ? undefined : 'new')}><Icon name="plus" /></button>{/if}
			</span>
		</fieldset>
		{#if form && !locked}
			{#key form}<OwnKindForm {planner} kind={form === 'change' ? kind.own : undefined} onclose={(made) => { form = undefined; if (made) chosen = made.id; }} />{/key}
		{:else if kind.own && !kind.own.removed && !locked}<div><button type="button" class="button quiet change" onclick={() => (form = 'change')}>Change this kind</button></div>{/if}
		{#if !locked}
			<form onsubmit={add}>
				<label class="visually-hidden" for="{uid}-add">Add to {kind.label}</label>
				<input id="{uid}-add" class="input" bind:value={text} maxlength="2200" autocomplete="off" autocapitalize="sentences" enterkeyhint="done" placeholder="Paste {kind.own ? 'a link, or: Name €20' : EXAMPLES[kind.id as OptionKind]}" />
				<button class="button">Add</button>
			</form>
		{/if}
		{#if live.length}{@render list(live)}{:else if !out.length}<p class="muted">Nothing here yet.</p>{/if}
		{#if out.length}<details><summary>Out ({out.length})</summary>{@render list(out)}</details>{/if}
	</section>

	<div class="side"><Questions {planner} /></div>
</div>

{#if open}
	{#key open.id}
		<Sheet title={optionKindName(plan, open)} onclose={() => (selected = undefined)}>
			<OptionDetails {planner} id={open.id} {today} {night} {chooses} onclose={() => (selected = undefined)} onopen={(id) => { selected = undefined; onopen(id); }} />
		</Sheet>
	{/key}
{/if}
{#if compares && !open}
	<Sheet title="Compare {kind.own ? kind.label : kind.label.toLowerCase()}" wide onclose={() => (compares = false)}>
		<CompareOptions {planner} options={live} {today} onopen={(id) => { compares = chooses = false; selected = id; }} onchoose={(id) => { compares = false; chooses = true; selected = id; }} />
	</Sheet>
{/if}

<style>
	.ideas {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 2.25rem;
	}
	.between {
		display: flex;
		align-items: center;
		justify-content: space-between;
		min-height: var(--target);
	}
	.kinds {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin: 0;
		padding: 0;
		border: 0;
	}
	.last {
		display: flex;
		min-width: 0;
	}
	.kinds label {
		position: relative;
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
		min-height: var(--target);
		padding: 0 0.875rem;
		border-radius: 2rem;
		background: var(--fill);
		font-size: 0.9375rem;
		cursor: pointer;
	}
	.kinds input {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	.kinds label:has(:checked) {
		background: var(--text);
		color: var(--bg);
	}
	.kinds label:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	.kinds label :global(svg) {
		width: 1.125rem;
		height: 1.125rem;
	}
	.change {
		margin-left: -0.875rem;
	}
	.count {
		font-size: 0.8125rem;
	}
	.kinds label:not(:has(:checked)) .count {
		color: var(--muted);
	}
	form {
		display: flex;
		gap: 0.5rem;
	}
	form .input {
		flex: 1;
		min-width: 0;
	}
	.entry {
		display: flex;
		align-items: center;
		gap: 0.75rem;
	}
	.open {
		display: grid;
		flex: 1;
		gap: 0.125rem;
		min-width: 0;
		padding: 0;
		border: 0;
		background: none;
		text-align: start;
		cursor: pointer;
	}
	.open .name {
		overflow-wrap: anywhere;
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
	.planned {
		color: var(--accent);
		font-weight: 550;
	}
	.price {
		display: grid;
		flex: 0 1 auto;
		max-width: 45%;
		text-align: end;
	}
	.old {
		color: var(--warn);
	}
	.star {
		position: relative;
		z-index: 1;
		flex: none;
		margin-right: -0.5rem;
		color: var(--muted);
	}
	.star[aria-pressed='true'] {
		color: var(--accent);
	}
	.star[aria-pressed='true'] :global(svg) {
		fill: currentColor;
	}
	summary {
		min-height: var(--target);
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
	@media (width >= 64rem) {
		.ideas {
			grid-template-columns: minmax(0, 1fr) 22rem;
			grid-template-rows: auto 1fr;
			gap: 2.25rem 4rem;
		}
		.shortlist {
			align-content: start;
			grid-column: 1;
			grid-row: 1 / span 2;
		}
		.side {
			grid-column: 2;
		}
	}
</style>
