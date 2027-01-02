<script lang="ts">
	import { TRIP_STATES, type TripChanges } from '../model.js';
	import { editMoney, parseMoney } from '../money.js';
	import { formatRange } from '../time.js';
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import Arrange from './Arrange.svelte';
	import Field from './Field.svelte';
	import OwnFields from './OwnFields.svelte';
	import PictureField from './PictureField.svelte';
	import { send, type Planner } from './planner.svelte.js';

	let { planner, deletes = false }: { planner: Planner; /** Opens with the question about the deletion. */ deletes?: boolean } = $props();
	// svelte-ignore state_referenced_locally (the page makes a new sheet each time)
	let asks = $state(deletes);
	let deleteError = $state('');
	let busy = $state(false);
	async function remove() {
		busy = true;
		deleteError = '';
		try {
			const id = encodeURIComponent(planner.view.id);
			await send(`/api/trips/${id}`, {}, 'DELETE');
			await goto(`/trips?deleted=${id}`);
		} catch (problem) {
			deleteError = (problem as Error).message;
		} finally {
			busy = false;
		}
	}
	/** A sheet takes the focus when it opens, so this comes after it. */
	const show = (element: HTMLElement) =>
		void tick().then(() => {
			element.scrollIntoView({ block: 'nearest' });
			element.querySelector('button')?.focus();
		});
	const uid = $props.id();
	const plan = $derived(planner.view.plan);
	/** Typed dates stay when another field of this sheet is saved, and over a reload. */
	let typed = $state<{ start?: string; end?: string }>({});
	/** The dates when the typing began. A reload can bring newer ones, and the owner must see what goes. */
	let seen = $state.raw<{ start: string | null; end: string | null }>();
	function type(key: 'start' | 'end', value: string) {
		seen ??= { start: plan.start, end: plan.end };
		typed[key] = value;
	}
	const newer = $derived(!!seen && (seen.start !== plan.start || seen.end !== plan.end));
	const start = $derived(typed.start ?? plan.start ?? '');
	const end = $derived(typed.end ?? plan.end ?? '');
	let moves = $state(true);
	let error = $state('');

	const save = (changes: TripChanges) => planner.change('Trip saved', [{ type: 'update_trip', changes }], { quiet: true });
	async function saveBudget(value: string) {
		try {
			return await save({ budget_minor: parseMoney(value, plan.currency) });
		} catch (problem) {
			return (problem as Error).message;
		}
	}
	async function saveDates(event: SubmitEvent) {
		event.preventDefault();
		error = (await planner.change('Dates changed', [{ type: 'set_dates', start: start || null, end: end || null, move_days: moves }], { quiet: true })) ?? '';
		if (!error) [typed, seen] = [{}, undefined];
	}
	const changed = $derived(start !== (plan.start ?? '') || end !== (plan.end ?? ''));
	const shifts = $derived(!!plan.start && !!start && start !== plan.start && plan.days.some((d) => d.items.length || d.title || d.notes));
</script>

<div class="details">
	<Field label="Name" value={plan.title} onsave={(title) => save({ title })} />
	<PictureField picture={plan.picture} save={(picture) => save({ picture })} />
	<form onsubmit={saveDates}>
		<div class="two">
			<div class="field"><label for="{uid}-start">First day</label><input id="{uid}-start" class="input" type="date" bind:value={() => start, (value) => type('start', value)} /></div>
			<div class="field"><label for="{uid}-end">Last day</label><input id="{uid}-end" class="input" type="date" min={start || undefined} bind:value={() => end, (value) => type('end', value)} /></div>
		</div>
		{#if shifts}<label class="check"><input type="checkbox" bind:checked={moves} />Move the whole plan with the first day</label>{/if}
		{#if changed && newer}<p class="small" role="status">Changed in the meantime: {formatRange(plan.start, plan.end)}.</p>{/if}
		{#if changed}<button class="button primary">{newer ? 'Use my dates' : 'Change the dates'}</button>{/if}
		{#if error}<p class="problem small" role="alert">{error}</p>{/if}
	</form>
	<div class="field">
		<label for="{uid}-status">Status</label>
		<select id="{uid}-status" class="input" value={plan.status} onchange={(e) => save({ status: e.currentTarget.value })}>
			{#if !TRIP_STATES.includes(plan.status)}<option value={plan.status}>{plan.status || 'None'}</option>{/if}
			{#each TRIP_STATES as state (state)}<option value={state}>{state[0]!.toUpperCase()}{state.slice(1)}</option>{/each}
		</select>
	</div>
	<div class="two">
		<Field label="Budget" value={editMoney(plan.budget_minor, plan.currency)} onsave={saveBudget} input={{ inputmode: 'decimal', placeholder: 'None' }} />
		<Field label="Currency" value={plan.currency} onsave={(currency) => (plan.budget_minor !== null ? Promise.resolve('Clear the budget first. The app does not convert it.') : save({ currency: currency.trim().toUpperCase() }))} input={{ maxlength: 3, autocapitalize: 'characters' }} />
	</div>
	<Field label="Time zone of the trip" value={plan.timezone} onsave={(timezone) => save({ timezone: timezone.trim() })} input={{ list: 'time-zones' }} />
	<p class="muted small">Each time without its own zone uses this one.</p>
	<OwnFields {planner} place="trip" where="this trip" values={plan.custom.values} />
	<Arrange {planner} />
	{#if planner.view.home === 'app' && planner.view.deletable}
		{#if asks}
			<div class="ask" role="group" aria-labelledby="{uid}-ask" {@attach show}>
				<p id="{uid}-ask">Delete “{plan.title}”? The list of trips can bring it back.</p>
				<p class="actions"><button type="button" class="button danger" disabled={busy} onclick={remove}>Delete the trip</button><button type="button" class="button quiet" onclick={() => (asks = false)}>Cancel</button></p>
				{#if deleteError}<p class="problem small" role="alert">{deleteError}</p>{/if}
			</div>
		{:else}<div><button type="button" class="button danger" onclick={() => (asks = true)}>Delete…</button></div>{/if}
	{/if}
</div>

<style>
	.details,
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	form {
		gap: 0.75rem;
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
	.ask {
		display: grid;
		gap: 0.5rem;
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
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
