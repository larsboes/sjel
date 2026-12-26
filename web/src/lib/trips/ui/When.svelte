<script lang="ts">
	import type { Window } from '../model.js';
	import { endFrom, firstDay, lastDay, lengthText, windowText } from '../possible.js';
	import { formatRange } from '../time.js';
	import Icon from './Icon.svelte';
	import type { Planner } from './planner.svelte.js';

	let { planner }: { planner: Planner } = $props();
	const uid = $props.id();
	const plan = $derived(planner.view.plan);
	const locked = $derived(planner.readonly);
	const windows = $derived([...plan.windows].sort((a, b) => firstDay(a.from).localeCompare(firstDay(b.from))));

	const MONTHS = Array.from({ length: 12 }, (_, i) => new Date(Date.UTC(2024, i)).toLocaleString('en-GB', { month: 'long', timeZone: 'UTC' }));
	const nextYear = new Date().getFullYear() + 1;

	/** The time that is open in a form: `new`, or the ID of one. */
	let edits = $state<string>();
	let form = $state({ exact: false, from: '', to: '', year: '', start: '', end: '', note: '' });
	let error = $state('');
	function edit(window?: Window) {
		const exact = window?.from.length === 10;
		form = {
			exact,
			from: window?.from.slice(5, 7) ?? '',
			to: window?.to.slice(5, 7) ?? '',
			year: window?.from.slice(0, 4) ?? String(nextYear),
			start: exact ? window!.from : '',
			end: exact ? window!.to : '',
			note: window?.note ?? ''
		};
		error = '';
		choosing = undefined;
		edits = window?.id ?? 'new';
	}
	async function save(event: SubmitEvent) {
		event.preventDefault();
		const { exact, from, to, year, start, end, note } = form;
		const last = to || from;
		// November to February ends in the next year.
		const range = exact ? { from: start, to: end || start } : from ? { from: `${year}-${from}`, to: `${Number(year) + (last < from ? 1 : 0)}-${last}` } : { from: String(year), to: String(year) };
		const values = { ...range, note: note.trim() };
		error = (await planner.change(edits === 'new' ? 'Possible time added' : 'Possible time saved', [edits === 'new' ? { type: 'add_window', window: { id: crypto.randomUUID(), ...values } } : { type: 'update_window', window_id: edits!, changes: values }], { quiet: true })) ?? '';
		if (!error) edits = undefined;
	}

	let choosing = $state<string>();
	let start = $state('');
	const end = $derived(start ? endFrom(start, plan.days.length, plan.length) : '');
	function choose(window: Window) {
		edits = undefined;
		error = '';
		start = window.from.length === 10 ? window.from : '';
		choosing = window.id;
	}
	async function setDates(event: SubmitEvent) {
		event.preventDefault();
		error = (await planner.change(`Dates set: ${formatRange(start, end)}`, [{ type: 'set_dates', start, end, move_days: true }], { quiet: true })) ?? '';
		if (!error) choosing = undefined;
	}

	let setsLength = $state(false);
	async function saveLength(event: SubmitEvent) {
		event.preventDefault();
		const data = new FormData(event.currentTarget as HTMLFormElement);
		const [min, max] = [Number(data.get('min')), Number(data.get('max'))];
		error = (await planner.change('Length saved', [{ type: 'update_trip', changes: { length: min || max ? { min: min || max, max: max || min } : null } }], { quiet: true })) ?? '';
		if (!error) setsLength = false;
	}
</script>

{#snippet problem()}{#if error}<p class="problem small" role="alert">{error}</p>{/if}{/snippet}

{#snippet editor()}
	<form class="panel" onsubmit={save}>
		{#if form.exact}
			<div class="two">
				<div class="field"><label for="{uid}-start">First day</label><input id="{uid}-start" class="input" type="date" required bind:value={form.start} /></div>
				<div class="field"><label for="{uid}-end">Last day</label><input id="{uid}-end" class="input" type="date" min={form.start || undefined} bind:value={form.end} /></div>
			</div>
		{:else}
			<div class="two">
				<div class="field"><label for="{uid}-from">From</label><select id="{uid}-from" class="input" bind:value={form.from}><option value="">Any month</option>{#each MONTHS as month, i (month)}<option value={String(i + 1).padStart(2, '0')}>{month}</option>{/each}</select></div>
				<div class="field"><label for="{uid}-to">To</label><select id="{uid}-to" class="input" bind:value={form.to} disabled={!form.from}><option value="">Same month</option>{#each MONTHS as month, i (month)}<option value={String(i + 1).padStart(2, '0')}>{month}</option>{/each}</select></div>
			</div>
			<div class="field"><label for="{uid}-year">Year</label><input id="{uid}-year" class="input" type="number" inputmode="numeric" min="1900" max="2200" required bind:value={() => form.year, (v) => (form.year = String(v ?? ''))} /></div>
		{/if}
		<label class="check"><input type="checkbox" bind:checked={form.exact} />Exact days</label>
		<div class="field"><label for="{uid}-note">Why this time</label><input id="{uid}-note" class="input" maxlength="1000" autocomplete="off" placeholder="Weather, price, holidays" bind:value={form.note} /></div>
		{@render problem()}
		<p class="actions">
			<button class="button primary">Save</button>
			<button type="button" class="button quiet" onclick={() => (edits = undefined)}>Cancel</button>
			{#if edits !== 'new'}<button type="button" class="button danger" onclick={() => { const window_id = edits!; edits = undefined; void planner.change('Possible time removed', [{ type: 'remove_window', window_id }]); }}>Remove</button>{/if}
		</p>
	</form>
{/snippet}

<section class="block">
	<h2>When</h2>
	{#if plan.start}<p class="dates">{formatRange(plan.start, plan.end)}</p>{/if}

	{#if windows.length}
		<ul class="rows" role="list">
			{#each windows as window (window.id)}
				<li class="window">
					{#if edits === window.id}{@render editor()}
					{:else}
						<div class="line">
							<div><p class="name">{windowText(window)}</p>{#if window.note}<p class="muted small">{window.note}</p>{/if}</div>
							{#if !locked}<button type="button" class="button icon" aria-label="Edit {windowText(window)}" onclick={() => edit(window)}><Icon name="edit" /></button>{/if}
						</div>
						{#if choosing === window.id}
							<form class="panel" onsubmit={setDates}>
								<div class="field"><label for="{uid}-first">First day</label><input id="{uid}-first" class="input" type="date" required min={firstDay(window.from)} max={lastDay(window.to)} bind:value={start} /></div>
								{#if end}<p class="small">{formatRange(start, end)}, for {plan.days.length < (plan.length?.min ?? 1) ? `at least ${plan.length!.min}` : `the ${plan.days.length} planned`} days.</p>{/if}
								{@render problem()}
								<p class="actions"><button class="button primary">Set the dates</button><button type="button" class="button quiet" onclick={() => (choosing = undefined)}>Cancel</button></p>
							</form>
						{:else if !locked}<button type="button" class="button quiet pick" onclick={() => choose(window)}>Choose a first day<span class="visually-hidden"> in {windowText(window)}</span></button>{/if}
					{/if}
				</li>
			{/each}
		</ul>
	{:else if !plan.start}<p class="muted">No possible time yet.</p>{/if}
	{#if edits === 'new'}{@render editor()}
	{:else if !locked}<div><button type="button" class="button" onclick={() => edit()}><Icon name="plus" />Possible time</button></div>{/if}

	{#if setsLength}
		<form class="panel" onsubmit={saveLength}>
			<div class="two">
				<div class="field"><label for="{uid}-min">At least, days</label><input id="{uid}-min" name="min" class="input" type="number" inputmode="numeric" min="1" max="366" value={plan.length?.min} /></div>
				<div class="field"><label for="{uid}-max">At most, days</label><input id="{uid}-max" name="max" class="input" type="number" inputmode="numeric" min="1" max="366" value={plan.length?.max} /></div>
			</div>
			{@render problem()}
			<p class="actions"><button class="button primary">Save</button><button type="button" class="button quiet" onclick={() => (setsLength = false)}>Cancel</button></p>
		</form>
	{:else if plan.length || !locked}
		<div class="line"><p>{plan.length ? lengthText(plan.length) : 'Length not set'}</p>{#if !locked}<button type="button" class="button quiet" onclick={() => { error = ''; setsLength = true; }}>{plan.length ? 'Change' : 'Set the length'}</button>{/if}</div>
	{/if}
</section>

<style>
	.line {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
	}
	.line .button {
		flex: none;
		margin-right: -0.5rem;
	}
	.window {
		display: grid;
		gap: 0.25rem;
	}
	.pick {
		justify-self: start;
		margin-left: -0.875rem;
	}
	.dates {
		font-weight: 620;
	}
	.panel {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	.two {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.75rem;
	}
	.check {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
	}
	.check input {
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.problem {
		color: var(--danger);
	}
</style>
