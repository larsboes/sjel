<script lang="ts">
	import { alternativesOf, findItem } from '../apply.js';
	import { spanOf } from '../insights.js';
	import { targetOf } from '../maps.js';
	import { nameOf, STATE_LABELS } from '../model.js';
	import { formatMoney } from '../money.js';
	import { addDays, formatDuration, localTime, shortDay, zoneName } from '../time.js';
	import { sourceLink } from '../ticket.js';
	import OwnValues from './OwnValues.svelte';
	import ItemPanel from './ItemPanel.svelte';
	import MapLinks from './MapLinks.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import type { Planner } from './planner.svelte.js';

	/** First what someone needs on the road. The form is one tap away. */
	type Props = {
		planner: Planner;
		id: string;
		/** A new item opens in the form. */
		edits: boolean;
		onclose: () => void;
		oncompare: (id: string) => void;
		onopen: (id: string, edits?: boolean) => void;
	};
	let { planner, id, edits: startsInForm, onclose, oncompare, onopen }: Props = $props();
	// svelte-ignore state_referenced_locally (the page makes a new component for another item)
	let edits = $state(startsInForm);

	const view = $derived(planner.view);
	const found = $derived(findItem(view.plan, id));

	/** The arrival that was taken away here, so it can come back. */
	let hidden = $state('');
	async function hide(arrived_at: string, removed: boolean) {
		if ((await planner.arrival(id, arrived_at, removed)) === null) hidden = removed ? arrived_at : '';
	}
	const lateness = (minutes: number) => (minutes > 0 ? `${formatDuration(minutes * 60_000)} late` : minutes < 0 ? `${formatDuration(-minutes * 60_000)} early` : 'on time');

	let copied = $state(false);
	async function copy(text: string) {
		try {
			await navigator.clipboard.writeText(text);
			copied = true;
			setTimeout(() => (copied = false), 2000);
		} catch {
			planner.say('The browser did not allow the copy. Select the code instead.', { problem: true });
		}
	}
</script>

{#if found}
	{const { item, day, index } = $derived(found)}
	{const place = $derived(item.place_id === null ? undefined : view.places[item.place_id])}
	{const target = $derived(targetOf(item, view.places))}
	{const span = $derived(spanOf(view.plan, day, item))}
	{const arrival = $derived(view.arrivals?.[item.id])}
	{const others = $derived(alternativesOf(day, item.id).length)}
	{const zone = $derived(item.timezone ?? view.plan.timezone)}
	{const endZone = $derived(item.end_timezone ?? zone)}
	{const crosses = $derived(endZone !== zone)}
	{const nights = $derived(`${item.end_days} ${item.end_days === 1 ? 'night' : 'nights'}`)}
	{const lastDay = $derived(day.date && item.end_days ? shortDay(addDays(day.date, item.end_days)) : '')}
	<div class="details">
		{#if edits}
			<ItemPanel {planner} {id} {onclose} {oncompare} {onopen} />
			<div><button type="button" class="button primary" onclick={() => (edits = false)}>Done</button></div>
		{:else}
			<div class="top">
				<div>
					<h3>{nameOf(item, view.places)}</h3>
					{#if place && item.title}<p class="muted small">{place.name}</p>{/if}
				</div>
				{#if !planner.readonly}<button type="button" class="button" onclick={() => (edits = true)}>Edit</button>{/if}
			</div>

			<div>
				<p class="muted small">{day.date ? shortDay(day.date) : `Day ${index + 1}`}</p>
				{#if item.kind === 'stay'}
					<p class="when number">{[item.time && `From ${item.time}`, nights].filter(Boolean).join(' · ')}</p>
					{#if lastDay || item.end_time}<p class="muted">Check-out {[lastDay, item.end_time].filter(Boolean).join(', ')}</p>{/if}
				{:else if item.time}
					<p class="when number">{item.time}{#if item.end_time}&nbsp;– {item.end_time}{/if}</p>
					<p class="muted">
						{[
							crosses ? `${zoneName(zone)} to ${zoneName(endZone)} time` : item.timezone && zone !== view.plan.timezone ? `${zoneName(zone)} time` : '',
							span?.end ? formatDuration(span.end - span.start) : '',
							item.end_time && lastDay ? `ends ${lastDay}` : ''
						].filter(Boolean).join(' · ')}
					</p>
				{:else}<p class="when muted">No time set</p>{/if}
				{#if arrival}
					<div class="arrived">
						<p>Arrived {localTime(Date.parse(arrival.arrived_at), endZone).time}, {lateness(arrival.delay_minutes)}</p>
						{#if !planner.readonly}<button type="button" class="button" aria-label="Remove the arrival" onclick={() => hide(arrival.arrived_at, true)}>Remove</button>{/if}
					</div>
				{:else if hidden}
					<div class="arrived"><p class="muted">Arrival removed</p><button type="button" class="button" onclick={() => hide(hidden, false)}>Undo</button></div>
				{/if}
				{#if item.minutes !== null && !span?.end}<p class="muted">Takes {formatDuration(item.minutes * 60_000)}</p>{/if}
			</div>

			{#if item.booking}
				<div class="booking">
					<div><p class="muted small">Booking code</p><p class="code">{item.booking}</p></div>
					<button type="button" class="button" onclick={() => copy(item.booking)}>{copied ? 'Copied' : 'Copy'}</button>
					<span class="visually-hidden" role="status">{copied ? 'Copied' : ''}</span>
				</div>
			{/if}

			{#if target}
				<div class="group">
					{#if item.location}<p class="address">{#if item.kind === 'transport'}<span class="muted small">From</span>{/if}{item.location}</p>{/if}
					<MapLinks to={target} />
				</div>
			{/if}
			{#if item.kind === 'transport' && item.destination}
				<div class="group">
					<p class="address"><span class="muted small">To</span>{item.destination}</p>
					<MapLinks to={{ name: item.destination, lat: null, lon: null }} />
				</div>
			{/if}
			{#if item.directions}<div class="group"><p class="muted small">Directions</p><NoteText of={item.directions} /></div>{/if}
			{#if item.notes}<div class="group"><p class="muted small">Note</p><NoteText of={item.notes} /></div>{/if}
			{#if item.links.length}
				<ul class="links" role="list">
					{#each item.links as link, i (i)}<li><a class="link" href={link.url} rel="noreferrer">{link.title}</a></li>{/each}
				</ul>
			{/if}

			<OwnValues custom={view.plan.custom} values={item.fields} />

			{#if item.kind !== 'note'}
				<p class="price">
					<span class={['number', { muted: item.cost_minor === null }]}>{item.cost_minor === null ? 'No price' : formatMoney(item.cost_minor, item.currency)}</span>
					<span class="muted small">{STATE_LABELS[item.state]}{#each view.plan.sources.filter((s) => item.source_ids.includes(s.id)) as source (source.id)}, {const link = $derived(sourceLink(source))}{#if link}<a href={link} rel="noreferrer">{source.title}</a>{:else}{source.title}{/if}{/each}</span>
				</p>
			{/if}
			{#if item.alternative_to !== null}
				<div><button type="button" class="button" onclick={() => oncompare(item.alternative_to!)}>Compare with the plan</button></div>
			{:else if others}
				<div><button type="button" class="button" onclick={() => oncompare(item.id)}>Compare {others + 1} options</button></div>
			{/if}
		{/if}
	</div>
{/if}

<style>
	.details {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
	}
	.top,
	.booking,
	.arrived {
		display: flex;
		align-items: start;
		justify-content: space-between;
		gap: 1rem;
	}
	h3 {
		font-size: 1.375rem;
		font-weight: 660;
		letter-spacing: -0.02em;
		line-height: 1.25;
		overflow-wrap: anywhere;
	}
	.when {
		font-size: 1.375rem;
		font-weight: 550;
		letter-spacing: -0.01em;
	}
	.booking {
		align-items: center;
		padding: 0.625rem 0.625rem 0.625rem 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	.booking .button {
		background: var(--surface);
	}
	.code {
		font: 600 1.25rem/1.3 ui-monospace, Menlo, monospace;
		letter-spacing: 0.04em;
		overflow-wrap: anywhere;
	}
	.group {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.5rem;
	}
	.address {
		display: grid;
		overflow-wrap: anywhere;
	}
	.links a {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
	}
	.price {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.75rem;
	}
</style>
