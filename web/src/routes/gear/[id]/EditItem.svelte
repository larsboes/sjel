<script lang="ts">
	import { untrack } from 'svelte';
	import { refreshAll } from '$app/navigation';
	import { send } from '#lib/records/send.js';
	import type { PageData } from './$types.js';

	type Props = { data: PageData; saved: (result: { batch: string; changed: number }) => void };
	let { data, saved }: Props = $props();

	/** The fields as the form shows them. Only the ones that differ from these are sent. */
	function current(from: PageData) {
		const { item } = from;
		const number = (n: number | null) => (n === null ? '' : String(n));
		return {
			status: item.status,
			category: item.kind,
			brand: item.brand,
			size: item.size,
			color: item.color,
			location: item.location,
			container: item.container,
			width_cm: number(item.width),
			depth_cm: number(item.depth),
			height_cm: number(item.height),
			packable: item.packing.packable,
			pack_location: item.packing.bag,
			weight_g: number(item.packing.weight),
			purchase_decision: item.wish.decision,
			next: item.wish.next,
			priority: number(item.wish.priority),
			price_eur: number(item.wish.price),
			shop_url: item.wish.shop,
			compare_url: item.wish.compare
		};
	}
	type Values = ReturnType<typeof current>;
	let dialog: HTMLDialogElement;
	let start = $state(untrack(() => current(data)));
	let values = $state<Values>(untrack(() => ({ ...start })));
	let startTypes = $state<string[]>([]);
	let types = $state<string[]>([]);
	let moreTypes = $state('');
	let revision = '';
	let problem = $state('');
	let stale = $state(false);
	let busy = $state(false);

	/** The form keeps the revision it was opened with, so a refresh behind it cannot hide a newer value. */
	export function open() {
		start = current(data);
		values = { ...start };
		startTypes = [...data.item.packing.tripTypes];
		types = [...startTypes];
		moreTypes = '';
		revision = data.item.revision;
		problem = '';
		stale = false;
		dialog.showModal();
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy) return;
		const changes: Record<string, unknown> = {};
		for (const name of Object.keys(start) as (keyof Values)[]) {
			// A number input gives a number or null.
			const value = String(values[name] ?? '');
			if (value.trim() !== start[name]) changes[name] = value;
		}
		const allTypes = [...new Set([...types, ...moreTypes.split(',').map((t) => t.trim().toLowerCase()).filter(Boolean)])];
		if ([...allTypes].sort().join('\n') !== [...startTypes].sort().join('\n')) changes.trip_types = allTypes;
		if (!Object.keys(changes).length) return dialog.close();
		busy = true;
		const answer = await send<{ batch: string; changed: number }>(
			'PATCH',
			`/api/records/items/${encodeURIComponent(data.item.id)}`,
			{ revision, values: changes }
		);
		busy = false;
		if ('problem' in answer) {
			({ problem, stale } = answer);
			return;
		}
		dialog.close();
		saved(answer.done);
	}
	async function reload() {
		await refreshAll();
		open();
	}

	const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
	/** An imported word that is no choice stays selectable, so saving something else does not drop it. */
	const withCurrent = (options: string[], value: string) => (options.includes(value) ? options : [...options, value]);
</script>

{#snippet field(name: keyof Values, label: string, list = '', mode?: 'decimal' | 'url')}
	<div class="field">
		<label for="edit-{name}">{label}</label>
		<input id="edit-{name}" class="input" maxlength="500" inputmode={mode} autocomplete="off" list={list || undefined} bind:value={values[name]} />
	</div>
{/snippet}
{#snippet whole(name: keyof Values, label: string)}
	<div class="field">
		<label for="edit-{name}">{label}</label>
		<input id="edit-{name}" class="input" inputmode="numeric" pattern="[0-9]*" maxlength="7" autocomplete="off" bind:value={values[name]} />
	</div>
{/snippet}
{#snippet choice(name: keyof Values, label: string, options: string[], none: string)}
	<div class="field">
		<label for="edit-{name}">{label}</label>
		<select id="edit-{name}" class="input" bind:value={values[name]}>
			{#each withCurrent(options, start[name]) as option (option)}
				<option value={option}>{option ? upper(option) : none}</option>
			{/each}
		</select>
	</div>
{/snippet}
{#snippet names(id: string, options: string[])}
	<datalist {id}>{#each options as option (option)}<option value={option}></option>{/each}</datalist>
{/snippet}

<dialog bind:this={dialog} class="sheet" aria-labelledby="edit-title">
	<form onsubmit={save}>
		<h2 id="edit-title">Edit {data.item.name}</h2>
		{@render choice('status', 'State', data.options.status, '')}
		<div class="pair">
			{@render field('location', 'Room', 'edit-rooms')}
			{@render field('container', 'Shelf', 'edit-shelves')}
		</div>
		{#if values.status === 'wishlist'}
			<h3>Wish</h3>
			{@render field('purchase_decision', 'Decision')}
			{@render field('next', 'Next step')}
			{@render whole('priority', 'Place in the buying order')}
			{@render field('price_eur', 'Price in euros', '', 'decimal')}
			{@render field('shop_url', 'Shop address', '', 'url')}
			{@render field('compare_url', 'Address to compare prices', '', 'url')}
		{/if}
		<h3>Packing</h3>
		<div class="pair">
			{@render choice('packable', 'Packs', data.options.packable, 'Not set')}
			{@render choice('pack_location', 'Bag', data.options.pack_location, 'No bag yet')}
		</div>
		{@render whole('weight_g', 'Weight in grams')}
		<fieldset>
			<legend>Kinds of trip</legend>
			{#each data.choices.tripTypes as type (type)}
				<label><input type="checkbox" value={type} bind:group={types} />{upper(type)}</label>
			{/each}
		</fieldset>
		<div class="field">
			<label for="edit-more-types">Other kinds of trip, separated by commas</label>
			<input id="edit-more-types" class="input" autocomplete="off" bind:value={moreTypes} />
		</div>
		<h3>Details</h3>
		{@render field('category', 'Kind', 'edit-kinds')}
		<div class="pair">
			{@render field('brand', 'Brand')}
			{@render field('size', 'Size')}
		</div>
		{@render field('color', 'Colour')}
		<div class="pair three">
			{@render whole('width_cm', 'Width in cm')}
			{@render whole('depth_cm', 'Depth in cm')}
			{@render whole('height_cm', 'Height in cm')}
		</div>
		{@render names('edit-rooms', data.choices.rooms)}
		{@render names('edit-shelves', data.choices.shelves)}
		{@render names('edit-kinds', data.choices.kinds)}
		<footer>
			{#if problem}
				<p class="notice" role="alert">
					{problem}
					{#if stale}<button type="button" class="button quiet" onclick={reload}>Load the item again</button>{/if}
				</p>
			{/if}
			<button class="button primary" disabled={busy}>Save</button>
			<button type="button" class="button" onclick={() => dialog.close()}>Cancel</button>
		</footer>
	</form>
</dialog>

<style>
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.875rem;
		padding: 1.25rem 1.25rem 0;
	}
	h3 {
		margin-top: 0.75rem;
	}
	.pair {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		align-items: end;
		gap: 0.75rem;
	}
	.three {
		grid-template-columns: repeat(3, minmax(0, 1fr));
	}
	fieldset {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1.25rem;
		margin: 0;
		padding: 0;
		border: 0;
	}
	legend {
		padding: 0;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 500;
	}
	fieldset label {
		display: inline-flex;
		align-items: center;
		gap: 0.5rem;
		min-height: var(--target);
	}
	input[type='checkbox'] {
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	footer {
		position: sticky;
		bottom: 0;
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		margin-inline: -1.25rem;
		padding: 0.75rem 1.25rem calc(0.75rem + env(safe-area-inset-bottom));
		background: var(--surface);
	}
	footer .notice {
		flex: 1 0 100%;
	}
</style>
