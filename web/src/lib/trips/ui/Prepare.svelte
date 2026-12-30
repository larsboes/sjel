<script lang="ts">
	import type { Preparation } from '#lib/server/trips/preparation.js';
	import type { Packed } from '../model.js';
	import { shortDay } from '../time.js';
	import type { Planner } from './planner.svelte.js';

	let { planner, prep, shown, openDay }: {
		planner: Planner; prep: Preparation; shown: string; openDay: (id: string) => void;
	} = $props();
	const days = $derived(planner.view.plan.days);
	const changed = $derived(days.length !== prep.dates.length || days.some((d, i) => d.date !== prep.dates[i]));
	const listed = $derived(new Set(planner.view.packing.map((p) => p.item_id)));
	const sets = $derived(changed ? [] : prep.outfits.sets);
	const pieces = $derived([...new Map(sets.flatMap((s) => s.pieces).map((p) => [p.id, p])).values()]);
	const missing = $derived(pieces.filter((p) => p.available && !listed.has(p.id)));
	let excluded = $state<string[]>([]);
	const chosen = $derived(missing.filter((p) => !excluded.includes(p.id)));
	function toggle(id: string) {
		excluded = excluded.includes(id) ? excluded.filter((other) => other !== id) : [...excluded, id];
	}
	let last = $state.raw<Packed[]>([]);
	const busy = $derived(planner.readonly || planner.saving > 0);
	async function add() {
		const entries = chosen.map((p) =>
			({ id: crypto.randomUUID(), item_id: p.id, name: '', count: 1, packed: false }));
		if (busy || !entries.length) return;
		const error = await planner.pack({ type: 'outfit', revision: prep.outfits.revision, entries }, {});
		if (!error) last = entries;
	}
	async function undo() {
		if (!busy && last.length && !await planner.pack({ type: 'undo-outfit', entries: last }, {})) last = [];
	}
</script>

{#if (shown === 'plan' || shown === 'packing') && (prep.events.length || sets.length || changed || last.length)}
	<details class="panel">
		<summary>Prepare this trip · {prep.events.length} possible {prep.events.length === 1 ? 'event' : 'events'} · {missing.length} {missing.length === 1 ? 'piece' : 'pieces'} to add</summary>
		{#each prep.events as event (event.id)}
			{const matches = $derived(days.filter((d) => d.date && event.day && d.date >= event.day && d.date <= (event.end || event.day)))}
			<section>
				<h3><a href="/events/{encodeURIComponent(event.id)}">{event.title}</a></h3>
				<p>{[event.verdict, event.day || 'No date', event.end, event.time, event.venue].filter(Boolean).join(' · ')}</p>
				{#each event.venues as place (place.href)}<a href={place.href}>{place.name}</a>{/each}
				{#if !matches.length && event.day}<p>No matching trip day</p>{/if}
				{#each matches as match (match.id)}
					{#if shown === 'plan'}<button class="button quiet" type="button" onclick={() => openDay(match.id)}>View {shortDay(match.date!)}</button>
					{:else}<span>{shortDay(match.date!)}</span>{/if}
				{/each}
			</section>
		{/each}
		{#if changed}<p>Trip dates changed. <a data-sveltekit-reload href="/trips/{encodeURIComponent(planner.view.id)}">Reload outfits</a></p>{/if}
		{#if sets.length}
			<section>
				<h3>Outfits on these dates</h3>
				<p class="small muted">Check the dates and pieces before adding one of each. The same item can appear in several outfits.</p>
				{#each sets as set (set.id)}
					<p>{shortDay(set.day)} · <b>{set.name}</b> · {set.pieces.map((p) => p.name).join(', ') || 'No pieces'}</p>
				{/each}
				{#each pieces as piece (piece.id)}
					<div class="piece">
						{#if !listed.has(piece.id) && piece.available}
							<label><input type="checkbox" checked={!excluded.includes(piece.id)} onchange={() => toggle(piece.id)} disabled={busy} /> {piece.name}</label>
						{:else}
							<span>{piece.name} · {listed.has(piece.id) ? 'On list' : 'Unavailable for packing'}</span>
						{/if}
						{#if piece.available}<a href="/gear/{encodeURIComponent(piece.id)}">{piece.location || 'Find in Gear'}</a>{/if}
					</div>
				{/each}
				{#if missing.length && !planner.readonly}
					<button class="button primary" type="button" onclick={add} disabled={busy || !chosen.length}>Add selected to packing ({chosen.length})</button>
				{/if}
			</section>
		{/if}
		{#if last.length}
			<p role="status">Added {last.length} to packing.</p>
			<button class="button" type="button" onclick={undo} disabled={busy}>Undo last addition</button>
		{/if}
	</details>
{/if}

<style>
	details { margin-block: 0.75rem; overflow-wrap: anywhere; }
	summary { font-weight: 600; cursor: pointer; padding-block: 0.75rem; }
	section { display: grid; justify-items: start; gap: 0.625rem; padding-block: 0.875rem; border-block-start: 1px solid var(--line); }
	.piece { display: flex; flex-wrap: wrap; align-items: center; gap: 0.75rem; }
	label { cursor: pointer; padding-block: 0.75rem; }
</style>
