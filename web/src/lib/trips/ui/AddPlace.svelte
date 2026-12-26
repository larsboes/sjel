<script lang="ts" module>
	import type { Kind } from '../model.js';
	import type { Spot } from './google.js';

	export type Added = { google: string; spot: Spot; name: string; to: string; kind: Kind };
</script>

<script lang="ts">
	import { KIND_LABELS } from '../model.js';
	import { shortDay } from '../time.js';
	import { PlaceSearch, type Found, type Google } from './google.js';
	import { focusFirst } from './parts.js';

	/**
	 * Searches Google for a place. The map is hidden meanwhile, because the terms for Europe allow the texts of a
	 * place only without a map. The plan gets the ID and the name that the owner writes.
	 */
	type Props = {
		google: Google;
		near: Spot | undefined;
		days: { id: string; date: string | null; title: string }[];
		day: string;
		/** An entry of the trip that has no pin yet, or none for a new one. */
		entry?: { name: string; location: string };
		/** Null when it is saved, else the reason why not. */
		onadd: (added: Added) => Promise<string | null>;
		onclose: () => void;
	};
	let { google, near, days, day, entry, onadd, onclose }: Props = $props();
	const uid = $props.id();
	// svelte-ignore state_referenced_locally (the page makes a new search for each entry)
	const search = new PlaceSearch(google);
	// svelte-ignore state_referenced_locally
	let text = $state(entry ? entry.location || entry.name : '');
	let found = $state.raw<Found[]>();
	let picked = $state.raw<{ place: Found; spot: Spot }>();
	let name = $state('');
	// svelte-ignore state_referenced_locally
	let to = $state(day);
	let kind = $state<Kind>('activity');
	let error = $state('');
	let busy = $state(false);
	const NO_ANSWER = 'Google gave no answer. There may be no connection, or the limit for today is used up.';

	$effect(() => {
		const typed = text;
		if (typed.trim().length < PlaceSearch.LEAST) {
			found = undefined;
			return;
		}
		let current = true;
		const timer = setTimeout(async () => {
			try {
				const answer = await search.suggest(typed, near);
				if (current) [found, error] = [answer, ''];
			} catch {
				if (current) error = NO_ANSWER;
			}
		}, 350);
		return () => {
			current = false;
			clearTimeout(timer);
		};
	});
	async function pick(place: Found) {
		busy = true;
		error = '';
		try {
			picked = { place, spot: await search.choose(place.id) };
			// The owner's words, not Google's, because only those may be stored.
			name = entry?.name ?? text.trim();
		} catch {
			error = NO_ANSWER;
		} finally {
			busy = false;
		}
	}
	async function add(event: SubmitEvent) {
		event.preventDefault();
		if (!name.trim()) return void (error = 'Give it a name.');
		busy = true;
		error = (await onadd({ google: picked!.place.id, spot: picked!.spot, name: name.trim(), to, kind })) ?? '';
		busy = false;
	}
	const dayName = (d: Props['days'][number], i: number) => `${d.date ? shortDay(d.date) : `Day ${i + 1}`}${d.title ? `, ${d.title}` : ''}`;
</script>

<section class="add" aria-labelledby="{uid}-title">
	<h2 id="{uid}-title">{entry ? `Find ${entry.name}` : 'Add a place'}</h2>
	{#if !picked}
		<div class="field" {@attach focusFirst}>
			<label for="{uid}-text">Search Google</label>
			<input id="{uid}-text" class="input" type="search" autocomplete="off" maxlength="200" placeholder="Name or address" aria-describedby="{uid}-count" bind:value={text} />
		</div>
		<p id="{uid}-count" class="visually-hidden" role="status">{found ? `${found.length} places found` : ''}</p>
		{#if found?.length}
			<div class="google">
				<ul class="rows" role="list">
					{#each found as place (place.id)}
						<li><button type="button" disabled={busy} onclick={() => pick(place)}><span>{place.name}</span>{#if place.where}<span class="muted small">{place.where}</span>{/if}</button></li>
					{/each}
				</ul>
				<p class="muted small" translate="no">Google Maps</p>
			</div>
		{:else if found}<p class="muted">Google found no place.</p>{/if}
		{#if error}<p class="problem small" role="alert">{error}</p>{/if}
		<div><button type="button" class="button quiet" onclick={onclose}>Cancel</button></div>
	{:else}
		<form onsubmit={add}>
			<div class="google">
				<p>{picked.place.name}</p>
				{#if picked.place.where}<p class="muted small">{picked.place.where}</p>{/if}
				<p class="muted small" translate="no">Google Maps</p>
			</div>
			{#if !entry}
				<div class="field" {@attach focusFirst}><label for="{uid}-name">Name in your trip</label><input id="{uid}-name" class="input" maxlength="200" autocomplete="off" bind:value={name} /></div>
				<div class="two">
					<div class="field">
						<label for="{uid}-to">Add to</label>
						<select id="{uid}-to" class="input" bind:value={to}>
							{#each days as d, i (d.id)}<option value={d.id}>{dayName(d, i)}</option>{/each}
							<option value="">Shortlist</option>
						</select>
					</div>
					<div class="field">
						<label for="{uid}-kind">Kind</label>
						<select id="{uid}-kind" class="input" bind:value={kind}>{#each ['activity', 'stay'] as const as value (value)}<option {value}>{KIND_LABELS[value]}</option>{/each}</select>
					</div>
				</div>
				<p class="muted small">The trip keeps your name for it and Google's ID of the place, and nothing else from Google.</p>
			{/if}
			{#if error}<p class="problem small" role="alert">{error}</p>{/if}
			<p class="actions"><button class="button primary" disabled={busy}>{entry ? 'Put it on the map' : 'Add'}</button><button type="button" class="button quiet" onclick={() => (picked = undefined)}>Another place</button><button type="button" class="button quiet" onclick={onclose}>Cancel</button></p>
		</form>
	{/if}
</section>

<style>
	.add,
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
		max-width: 36rem;
	}
	.google {
		display: grid;
		gap: 0.25rem;
		padding: 0.75rem 0.875rem;
		border: 1px solid var(--line);
		border-radius: var(--radius);
	}
	li button {
		display: grid;
		width: 100%;
		min-height: var(--target);
		padding: 0.375rem 0;
		border: 0;
		background: none;
		text-align: start;
		cursor: pointer;
	}
	.two {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.75rem;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.25rem 0.5rem;
	}
	.problem {
		color: var(--danger);
	}
</style>
