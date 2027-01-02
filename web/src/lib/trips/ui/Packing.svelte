<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import { formatWeight, weigh } from '../insights.js';
	import { gearHref, type Gear, type Packed } from '../model.js';
	import { countFor, groupLines, suggested, type By } from '../packing.js';
	import Icon from './Icon.svelte';
	import Sheet from './Sheet.svelte';
	import type { Planner } from './planner.svelte.js';

	let { planner, offline, stored = {} }: { planner: Planner; offline: boolean; /** Where each item is kept. The offline copy does not know it. */ stored?: Record<string, string> } = $props();
	const uid = $props.id();
	const view = $derived(planner.view);
	const packing = $derived(view.packing);
	const done = $derived(packing.filter((p) => p.packed).length);
	const weight = $derived(weigh(packing, view.gear));
	const placed = $derived(packing.some((p) => p.item_id !== null && stored[p.item_id]));
	let chosen = $state<By>('bag');
	const by = $derived(chosen === 'place' && !placed ? 'bag' : chosen);
	const GROUPINGS: [By, string][] = [['bag', 'By bag'], ['category', 'By category'], ['place', 'By place']];
	const groups = $derived(groupLines(packing, view.gear, by, stored));

	let edits = $state(false);
	let choosing = $state(false);
	let choices = $state.raw<Gear[]>();
	let failed = $state(false);
	let search = $state('');
	const types = $derived([...new Set([...(choices ?? []).flatMap((c) => c.tripTypes), ...view.plan.types])].filter((t) => t !== 'all').sort());
	const fits = $derived(suggested(choices ?? [], view.plan, packing));
	const listed = $derived(new Set(packing.map((p) => p.item_id)));
	const matches = $derived.by(() => {
		const words = search.toLowerCase().split(/\s+/).filter(Boolean);
		return words.length ? (choices ?? []).filter((c) => !listed.has(c.id) && words.every((w) => `${c.name} ${c.category}`.toLowerCase().includes(w))).slice(0, 30) : [];
	});

	async function choose() {
		choosing = true;
		failed = false;
		try {
			const response = await fetch('/api/trips/gear');
			if (!response.ok) throw new Error();
			choices = (await response.json()) as Gear[];
		} catch {
			failed = true;
		}
	}
	/** Only the page knows where things are kept, so it loads again for what came onto the list. */
	function closeChooser() {
		choosing = false;
		if (!offline && packing.some((p) => p.item_id !== null && !Object.hasOwn(stored, p.item_id))) void refreshAll();
	}
	const lineFor = (item: Gear): Packed => ({ id: crypto.randomUUID(), item_id: item.id, name: '', count: countFor(item, view.plan.days.length), packed: false });
	function addLines(entries: Packed[], items: Gear[] = []) {
		void planner.pack({ type: 'add', entries }, { packing: [...packing, ...entries], gear: { ...view.gear, ...Object.fromEntries(items.map((i) => [i.id, i])) } });
	}
	function set(line: Packed, change: { packed?: boolean; count?: number }) {
		void planner.pack({ type: 'set', id: line.id, ...change }, { packing: packing.map((p) => (p.id === line.id ? { ...p, ...change } : p)) });
	}
	let removed = $state.raw<Packed>();
	function remove(line: Packed) {
		removed = line;
		void planner.pack({ type: 'remove', ids: [line.id] }, { packing: packing.filter((p) => p.id !== line.id) });
	}
	const label = (line: Packed) => (line.item_id === null ? line.name : (view.gear[line.item_id]?.name ?? 'An item that is missing'));
	const toggleType = (type: string) => {
		const now = view.plan.types;
		void planner.change('Kind of trip changed', [{ type: 'update_trip', changes: { types: now.includes(type) ? now.filter((t) => t !== type) : [...now, type] } }]);
	};
	function addText(event: SubmitEvent) {
		event.preventDefault();
		const form = event.currentTarget as HTMLFormElement;
		const name = String(new FormData(form).get('name')).trim();
		if (!name) return;
		addLines([{ id: crypto.randomUUID(), item_id: null, name, count: 1, packed: false }]);
		form.reset();
	}
</script>

{#snippet pick(item: Gear)}
	<li>
		<span class="choice"><span>{item.name}</span><span class="muted small">{[item.category, item.weight ? formatWeight(item.weight) : 'No weight', countFor(item, view.plan.days.length) > 1 ? `${countFor(item, view.plan.days.length)} of ${item.quantity}` : ''].filter(Boolean).join(' · ')}</span></span>
		<button type="button" class="button icon" aria-label="Add {item.name}" onclick={() => addLines([lineFor(item)], [item])}><Icon name="plus" /></button>
	</li>
{/snippet}

<div class="packing">
	<div class="head">
		<div class="sum">
			<p class="big number">{packing.length ? `${done} of ${packing.length} packed` : 'Nothing on the list'}</p>
			{#if packing.length}
				<progress value={done} max={packing.length} aria-label="Packed"></progress>
				<p class="muted small">
					{[
						`${formatWeight(weight.bag)} in bags`,
						weight.worn ? `${formatWeight(weight.worn)} worn` : '',
						weight.unknown ? `${weight.unknown} without a weight, not counted` : ''
					].filter(Boolean).join(' · ')}
				</p>
			{/if}
		</div>
		{#if !planner.readonly}<button type="button" class="button primary" onclick={choose}>Choose gear</button>{/if}
	</div>

	{#if packing.length}
		<div class="between">
		<fieldset class="by">
			<legend class="visually-hidden">Group by</legend>
			{#each GROUPINGS.filter(([value]) => value !== 'place' || placed) as [value, name] (value)}
				<label><input type="radio" name="{uid}-by" {value} checked={by === value} onchange={() => (chosen = value)} />{name}</label>
			{/each}
		</fieldset>
		{#if !planner.readonly}<button type="button" class="button quiet" aria-pressed={edits} onclick={() => (edits = !edits)}>{edits ? 'Done' : 'Edit list'}</button>{/if}
		</div>
	{/if}

	{#each groups as group (group.title)}
		<section class="block">
			<h2>{group.title} <span class="count">{group.lines.filter((l) => l.packed).length}/{group.lines.length}</span></h2>
			<ul role="list" class="rows lines">
				{#each group.lines as line (line.id)}
					{const item = $derived(line.item_id === null ? undefined : view.gear[line.item_id])}
					<li class={{ packed: line.packed }}>
						<label class="tick">
							<input type="checkbox" checked={line.packed} disabled={planner.readonly} onchange={(e) => set(line, { packed: e.currentTarget.checked })} />
							<span class={['name', { missing: line.item_id !== null && !item }]}>{label(line)}</span>
						</label>
						{#if line.count > 1 || (edits && item && item.quantity > 1)}
							{#if planner.readonly || !edits}<span class="muted number">×{line.count}</span>{:else}
								<select class="count number" aria-label="How many: {label(line)}" value={line.count} onchange={(e) => set(line, { count: Number(e.currentTarget.value) })}>
									{#each Array.from({ length: Math.max(item?.quantity ?? 1, line.count) }, (_, i) => i + 1) as n (n)}<option value={n}>×{n}</option>{/each}
								</select>
							{/if}
						{/if}
						{#if item}
							{const weight = $derived(item.weight ? formatWeight(item.weight * line.count) : 'No weight')}
							{#if offline || edits}<span class="weight number">{weight}</span>
							{:else}<a class="weight number" href={gearHref(item.id)}><span class="visually-hidden">Open {item.name}, </span>{weight}<Icon name="right" /></a>{/if}
						{/if}
						{#if edits && !planner.readonly}<button type="button" class="button icon" aria-label="Remove {label(line)}" onclick={() => remove(line)}><Icon name="close" /></button>{/if}
					</li>
				{/each}
			</ul>
		</section>
	{/each}

	{#if !planner.readonly}
		<form class="text" onsubmit={addText}>
			<label class="visually-hidden" for="{uid}-name">Something that is no item</label>
			<input id="{uid}-name" name="name" class="input" maxlength="200" autocomplete="off" placeholder="Add something else, such as snacks" />
			<button class="button">Add</button>
		</form>
		{#if removed && !packing.some((p) => p.id === removed!.id)}
			<p class="muted small" role="status">Removed {label(removed)}. <button type="button" class="button quiet" onclick={() => { const line = removed!; removed = undefined; addLines([line]); }}>Undo</button></p>
		{/if}
	{:else if !packing.length}
		<p class="empty">{offline ? 'The offline copy has no packing list.' : 'This trip lives in the vault, so its list cannot start here. The list in the Gear screen of the native apps counts.'}</p>
	{/if}
</div>

{#if choosing}
	<Sheet title="Choose gear" onclose={closeChooser}>
		<div class="chooser">
			{#if failed}
				<p class="notice">The items did not load. Check the connection and open this again.</p>
			{:else if !choices}
				<p class="muted">Loading…</p>
			{:else}
				<input class="input" type="search" aria-label="Search packable items" placeholder="Search packable items" autocomplete="off" bind:value={search} />
				{#if search.trim()}
					<ul class="picks" role="list">{#each matches as item (item.id)}{@render pick(item)}{:else}<li class="muted">No packable item matches, or it is on the list already.</li>{/each}</ul>
				{:else}
					{#if types.length}
						<fieldset class="types">
							<legend class="small muted">Kind of trip</legend>
							{#each types as type (type)}<label class="type"><input type="checkbox" checked={view.plan.types.includes(type)} onchange={() => toggleType(type)} />{type}</label>{/each}
						</fieldset>
					{/if}
					{#if fits.length}
						<div class="between">
							<h3>Fits this trip</h3>
							<button type="button" class="button quiet" onclick={() => addLines(fits.map(lineFor), fits)}>Add all {fits.length}</button>
						</div>
						<p class="muted small">From the trip kinds of your items. An item that you own several times counts once for each of the {view.plan.days.length} days.</p>
						<ul class="picks" role="list">{#each fits as item (item.id)}{@render pick(item)}{/each}</ul>
					{:else}
						<p class="muted">{view.plan.types.length ? 'No other item has this kind of trip.' : types.length ? 'Choose a kind of trip to see what fits.' : 'No item has a kind of trip yet. Search for an item.'}</p>
					{/if}
				{/if}
			{/if}
		</div>
	</Sheet>
{/if}

<style>
	.packing {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.75rem;
		max-width: 44rem;
	}
	.head {
		display: flex;
		flex-wrap: wrap;
		align-items: start;
		justify-content: space-between;
		gap: 1rem;
	}
	.sum {
		display: grid;
		flex: 1 1 15rem;
		gap: 0.375rem;
	}
	.big {
		font-size: 1.375rem;
		font-weight: 660;
		letter-spacing: -0.02em;
	}
	progress {
		width: 100%;
		max-width: 20rem;
		height: 0.375rem;
		border: 0;
		border-radius: 1rem;
		background: var(--fill-strong);
		accent-color: var(--accent);
		appearance: none;
		overflow: hidden;
	}
	progress::-webkit-progress-bar {
		background: var(--fill-strong);
	}
	progress::-webkit-progress-value {
		background: var(--accent);
		transition: inline-size var(--quick);
	}
	progress::-moz-progress-bar {
		background: var(--accent);
	}
	.by {
		display: inline-flex;
		flex-wrap: wrap;
		justify-self: start;
		gap: 0.125rem;
		min-width: 0;
		margin: 0;
		padding: 0.1875rem;
		border: 0;
		border-radius: 0.625rem;
		background: var(--fill);
	}
	.by label {
		position: relative;
		display: inline-flex;
		align-items: center;
		min-height: calc(var(--target) - 0.375rem);
		padding: 0 0.875rem;
		border-radius: 0.5rem;
		color: var(--muted);
		font-size: 0.875rem;
		font-weight: 500;
		cursor: pointer;
	}
	.by input {
		position: absolute;
		inset: 0;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	.by label:has(:checked) {
		background: var(--surface);
		box-shadow: 0 1px 3px rgb(0 0 0 / 0.12);
		color: var(--text);
	}
	.by label:has(:focus-visible) {
		outline: 2px solid var(--accent);
	}
	.lines li {
		padding-block: 0.125rem;
	}
	.lines li,
	.picks li {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		min-height: 2.75rem;
	}
	.tick {
		display: flex;
		flex: 1;
		align-items: center;
		gap: 0.75rem;
		min-width: 0;
		min-height: 2.75rem;
		cursor: pointer;
	}
	input[type='checkbox'] {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.name {
		min-width: 0;
		font-weight: 450;
		overflow-wrap: anywhere;
		transition: color var(--quick);
	}
	.packed .name {
		color: var(--muted);
		text-decoration: line-through;
		text-decoration-color: var(--control-line);
	}
	.missing {
		color: var(--warn);
	}
	.count {
		min-height: var(--target);
		padding: 0 0.25rem;
		border: 0;
		border-radius: var(--radius-small);
		background: var(--fill);
	}
	.weight {
		display: inline-flex;
		align-items: center;
		justify-content: end;
		min-width: 5rem;
		min-height: 2.75rem;
		color: var(--muted);
		font-size: 0.875rem;
		text-decoration: none;
	}
	a.weight {
		margin-right: -0.25rem;
	}
	a.weight:hover {
		color: var(--accent);
	}
	.weight :global(svg) {
		width: 1.125rem;
		height: 1.125rem;
	}
	.text {
		display: flex;
		gap: 0.5rem;
	}
	.chooser {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	.choice {
		display: grid;
		flex: 1;
		min-width: 0;
		padding: 0.375rem 0;
	}
	.between {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
	}
	.types {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin: 0;
		padding: 0;
		border: 0;
	}
	.types legend {
		padding: 0 0 0.375rem;
	}
	.type {
		position: relative;
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		padding: 0 0.875rem;
		border-radius: 2rem;
		background: var(--fill);
		font-size: 0.9375rem;
		cursor: pointer;
	}
	.type input {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		opacity: 0;
		cursor: pointer;
	}
	.type:has(:checked) {
		background: var(--accent);
		color: var(--on-accent);
	}
	.type:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
</style>
