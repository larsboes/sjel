<script lang="ts">
	import { tick, untrack } from 'svelte';
	import { stayFits } from '../insights.js';
	import { OPTION_STATUS, STATE_LABELS, STATUS_LABELS, type OptionChanges, type Option } from '../model.js';
	import { decimals, editMoney, parseMoney } from '../money.js';
	import { chooseOption, chooseRoute, hostOf, isPerNight, isPlanned, nightsOf, parseDuration, parsePrice, parseStops, priceText, editPrice, routeDays, stopsText } from '../options.js';
	import { formatDuration, formatRange, shortDay } from '../time.js';
	import { fieldsPlace, optionKindName } from '../custom.js';
	import Field from './Field.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import OwnFields from './OwnFields.svelte';
	import OwnValues from './OwnValues.svelte';
	import type { Planner } from './planner.svelte.js';

	type Props = { planner: Planner; id: string; today: string; /** The day whose night needs a stay. */ night?: string; /** Starts with the form that puts it into the plan. */ chooses?: boolean; onclose: () => void; onopen: (item: string) => void };
	let { planner, id, today, night, chooses = false, onclose, onopen }: Props = $props();
	const uid = $props.id();
	const plan = $derived(planner.view.plan);
	const option = $derived(plan.shortlist.find((o) => o.id === id));
	const locked = $derived(planner.readonly);

	const save = (changes: OptionChanges) => planner.change('Saved', [{ type: 'update_option', option_id: id, changes }], { quiet: true });
	/** Saves what `read` makes of the text, or shows why it cannot. */
	const read = (parse: (text: string) => OptionChanges) => async (text: string) => {
		try {
			return await save(parse(text));
		} catch (problem) {
			return (problem as Error).message;
		}
	};
	const url = (text: string) => {
		const value = text.trim();
		if (!value) return { url: '', ...(option!.state === 'quoted' ? { state: 'unverified' as const } : {}) };
		const link = /^https?:\/\//.test(value) ? value : `https://${value}`;
		if (!hostOf(link)) throw new Error('This is not a link.');
		return { url: link };
	};
	const price = (text: string) => ({ ...parsePrice(text, option!.currency), noted_on: today });
	const currency = (text: string) => {
		const code = text.trim().toUpperCase();
		if (!/^[A-Z]{3}$/.test(code)) throw new Error('A currency has three letters, such as EUR.');
		const [price_minor, price_max_minor] = [option!.price_minor, option!.price_max_minor].map((minor) => {
			const amount = minor === null ? null : minor * 10 ** (decimals(code) - decimals(option!.currency));
			if (amount !== null && !Number.isInteger(amount)) throw new Error(`${code} has fewer decimals. Change the price first.`);
			return amount;
		}) as [number | null, number | null];
		return { currency: code, price_minor, price_max_minor };
	};

	let puts = $state(false);
	let day = $state('');
	let nights = $state('1');
	let cost = $state('');
	let error = $state('');
	function start(of: Option) {
		const fits = of.kind === 'stay' ? stayFits(plan, today, night) : undefined;
		day = fits?.day.id ?? plan.days[0]?.id ?? '';
		nights = String(fits?.nights ?? 1);
		cost = isPerNight(of) ? '' : editMoney(of.price_minor, of.currency);
		puts = true;
	}
	untrack(() => chooses && option && start(option));
	/** It opens below the fields, which is under the edge of a phone. The sheet itself opens after its content. */
	const inView = (box: HTMLElement) =>
		void tick().then(() => {
			box.scrollIntoView({ block: 'center' });
			box.querySelector<HTMLElement>('select, button')?.focus({ preventScroll: true });
		});
	async function put(event: SubmitEvent) {
		event.preventDefault();
		let amount: number | null;
		try {
			amount = parseMoney(cost, option!.currency);
		} catch (problem) {
			error = (problem as Error).message;
			return;
		}
		const target = { dayId: day, itemId: crypto.randomUUID(), sourceId: crypto.randomUUID(), nights: Number(nights), cost: amount };
		error = (await planner.change(`${option!.title} is in the plan`, chooseOption(plan, option!, target), { quiet: true })) ?? '';
		if (!error) onclose();
	}
	const named = $derived(option ? routeDays(option) : []);
	const items = $derived(plan.days.reduce((sum, d) => sum + d.items.length, 0));
	async function useRoute() {
		error = (await planner.change(`${option!.title} is the route`, chooseRoute(plan, option!, () => crypto.randomUUID()), { quiet: true })) ?? '';
		if (!error) onclose();
	}
	const dayName = (i: number) => {
		const d = plan.days[i]!;
		return `${d.date ? shortDay(d.date) : `Day ${i + 1}`}${d.title ? `, ${d.title}` : ''}`;
	};
	async function remove() {
		if (!(await planner.change('Removed from the shortlist', [{ type: 'remove_option', option_id: id }]))) onclose();
	}
</script>

{#if option}
	{const travels = $derived(option.kind === 'flight' || option.kind === 'train')}
	{const route = $derived(option.kind === 'route')}
	<div class="option">
		<Field label="Name" hideLabel readonly={locked} value={option.title} onsave={(title) => save({ title })} input={{ placeholder: 'Name' }} />
		{#if option.url}<p><a class="link" href={option.url} rel="noreferrer">Open {hostOf(option.url)}</a></p>{/if}

		{#if !locked}
			<fieldset class="status">
				<legend class="visually-hidden">Status</legend>
				{#each OPTION_STATUS as status (status)}<label><input type="radio" name="{uid}-status" checked={option.status === status} onchange={() => planner.change(STATUS_LABELS[status], [{ type: 'update_option', option_id: id, changes: { status } }])} />{STATUS_LABELS[status]}</label>{/each}
			</fieldset>
		{/if}

		{#if route && (!locked || option.stops.length)}
			<Field label="Stops with their nights, one in each line" long readonly={locked} value={stopsText(option)} onsave={read((text) => ({ stops: parseStops(text) }))} input={{ placeholder: 'Harbour Town 3' }} />
			{#if option.stops.length}<p class="muted small">{nightsOf(option)} nights, {named.length} days</p>{/if}
		{/if}
		{#if !route}
			<div class={{ two: travels }}>
				<Field label={travels ? 'From' : 'Where'} readonly={locked} value={option.location} onsave={(location) => save({ location })} />
				{#if travels}<Field label="To" readonly={locked} value={option.destination} onsave={(destination) => save({ destination })} />{/if}
			</div>
			<div class="two">
				<Field label={travels ? 'Departs' : option.kind === 'stay' ? 'Check-in' : 'Starts'} readonly={locked} value={option.time ?? ''} onsave={(time) => save({ time: time || null })} input={{ type: 'time' }} />
				<Field label={travels ? 'Arrives' : option.kind === 'stay' ? 'Check-out' : 'Ends'} readonly={locked} value={option.end_time ?? ''} onsave={(end_time) => save({ end_time: end_time || null })} input={{ type: 'time' }} />
			</div>
		{/if}
		{#if option.kind !== 'stay'}<Field label={route ? 'Travel time in total' : 'Duration'} readonly={locked} value={option.minutes === null ? '' : formatDuration(option.minutes * 60_000)} onsave={read((text) => ({ minutes: parseDuration(text), noted_on: today }))} input={{ placeholder: 'Such as 4 h 20 min' }} />{/if}

		<div class="price">
			<Field label="Price" readonly={locked} value={editPrice(option)} onsave={read(price)} input={{ placeholder: '45, or 45-90' }} />
			<Field label="Currency" readonly={locked} value={option.currency} onsave={read(currency)} input={{ maxlength: 3, autocapitalize: 'characters', spellcheck: false }} />
		</div>
		<Field label="What the price covers" readonly={locked} value={option.price_note} onsave={(price_note) => save({ price_note })} input={{ placeholder: 'Such as per night, or two people and return' }} />
		<div class="two">
			<Field label="Noted on" readonly={locked} value={option.noted_on ?? ''} onsave={(noted_on) => save({ noted_on: noted_on || null })} input={{ type: 'date', max: today }} />
			<div class="field">
				<label for="{uid}-state">Price and duration</label>
				<select id="{uid}-state" class="input select" disabled={locked} value={option.state} onchange={(e) => planner.change('Saved', [{ type: 'update_option', option_id: id, changes: { state: e.currentTarget.value as Option['state'] } }])}>
					{#each ['unverified', 'estimated', 'quoted'] as const as state (state)}<option value={state} disabled={state === 'quoted' && !option.url}>{STATE_LABELS[state]}</option>{/each}
				</select>
			</div>
		</div>
		{#if !locked}
			<Field label="Note" long value={option.note} onsave={(note) => save({ note })} />
			<Field label="Link" value={option.url} onsave={read(url)} input={{ inputmode: 'url', autocapitalize: 'none', maxlength: 2000, placeholder: 'Paste a link' }} />
			<OwnFields {planner} place={fieldsPlace(plan, option)} where={`everything of the kind ${travels ? 'Flight, Train or Transport' : optionKindName(plan, option)} in this trip`} values={option.fields} of={{ option_id: id }} />
		{:else}
			{#if option.note}<NoteText of={option.note} />{/if}
			<OwnValues custom={plan.custom} values={option.fields} />
		{/if}

		{#if isPlanned(plan, option)}
			<div><button type="button" class="button" onclick={() => onopen(option.item_id!)}>Open it in the plan</button></div>
		{:else if !locked && route && named.length}
			{#if puts}
				<div class="panel" {@attach inView}>
					<p>Names {named.length} days after the stops{named.length > plan.days.length ? ` and adds ${named.length - plan.days.length}` : ''}.{#if items}&nbsp;The {items} planned items stay on their days, so check them after this.{/if}{#if plan.days.length > named.length}&nbsp;The last {plan.days.length - named.length} days stay as they are.{/if}</p>
					{#if plan.start}<p class="muted small">The trip starts on {formatRange(plan.start, plan.start)}.</p>{/if}
					{#if error}<p class="problem small" role="alert">{error}</p>{/if}
					<p class="actions"><button type="button" class="button primary" onclick={useRoute}>Use this route</button><button type="button" class="button quiet" onclick={() => (puts = false)}>Cancel</button></p>
				</div>
			{:else}<div><button type="button" class="button primary" onclick={() => (puts = true)}>Use this route…</button></div>{/if}
		{:else if !locked && !route}
			{#if puts}
				<form class="panel" onsubmit={put} {@attach inView}>
					<div class="field"><label for="{uid}-day">Day</label><select id="{uid}-day" class="input" bind:value={day}>{#each plan.days as d, i (d.id)}<option value={d.id}>{dayName(i)}</option>{/each}</select></div>
					<div class="two">
						{#if option.kind === 'stay'}<div class="field"><label for="{uid}-nights">Nights</label><input id="{uid}-nights" class="input" type="number" inputmode="numeric" min="0" max="366" required bind:value={() => nights, (v) => (nights = String(v ?? ''))} /></div>{/if}
						<div class="field"><label for="{uid}-cost">Total price, {option.currency}</label><input id="{uid}-cost" class="input" inputmode="decimal" autocomplete="off" placeholder="Unknown" bind:value={cost} /></div>
					</div>
					{#if option.price_note || option.price_max_minor !== null}<p class="muted small">The noted price is {[option.price_minor !== null && (option.price_max_minor !== null || isPerNight(option)) ? priceText(option) : '', option.price_note].filter(Boolean).join(', ')}.</p>{/if}
					{#if error}<p class="problem small" role="alert">{error}</p>{/if}
					<p class="actions"><button class="button primary">Put it into the plan</button><button type="button" class="button quiet" onclick={() => (puts = false)}>Cancel</button></p>
				</form>
			{:else}<div><button type="button" class="button primary" onclick={() => start(option)}>Put it into the plan…</button></div>{/if}
		{/if}
		{#if !locked}<div><button type="button" class="button danger" onclick={remove}>Remove from the shortlist</button></div>{/if}
	</div>
{/if}

<style>
	.option,
	.panel {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.875rem;
	}
	.panel {
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	.two {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(8rem, 1fr));
		gap: 0.75rem;
	}
	.price {
		display: grid;
		grid-template-columns: minmax(0, 1fr) 6rem;
		gap: 0.75rem;
	}
	.link {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		overflow-wrap: anywhere;
	}
	.select {
		border-color: transparent;
		background-color: var(--fill);
	}
	.status {
		display: inline-flex;
		justify-self: start;
		gap: 0.125rem;
		margin: 0;
		padding: 0.1875rem;
		border: 0;
		border-radius: 0.625rem;
		background: var(--fill);
	}
	.status label {
		position: relative;
		display: inline-flex;
		align-items: center;
		min-height: calc(var(--target) - 0.375rem);
		padding: 0 0.875rem;
		border-radius: 0.5rem;
		color: var(--muted);
		font-size: 0.875rem;
		font-weight: 500;
	}
	.status input {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	.status label:has(:checked) {
		background: var(--surface);
		box-shadow: 0 1px 3px rgb(0 0 0 / 0.12);
		color: var(--text);
	}
	.status label:has(:focus-visible) {
		outline: 2px solid var(--accent);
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
