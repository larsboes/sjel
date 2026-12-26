<script lang="ts">
	import { FIELD_TYPES, fieldsFor, readValue, TYPE_LABELS, valueText, type FieldType, type OwnField, type Value, type Values } from '../custom.js';
	import type { Operation } from '../model.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import { focusFirst, otherParts } from './parts.js';
	import type { Planner } from './planner.svelte.js';

	type Props = {
		planner: Planner;
		/** Where the fields belong, such as `stay`, and how a person calls it. */
		place: string;
		where: string;
		values: Values | undefined;
		of?: { item_id?: string; option_id?: string };
	};
	let { planner, place, where, values, of = {} }: Props = $props();
	const uid = $props.id();
	const custom = $derived(planner.view.plan.custom);
	const { fields, unused } = $derived(fieldsFor(custom, place, values));

	let adds = $state(false);
	let arranges = $state(false);
	let type = $state<FieldType>('text');
	let error = $state('');
	let others = $state.raw<OwnField[]>([]);
	const offered = $derived(others.filter((f) => f.on === place && !custom.fields.some((own) => own.id === f.id)));

	async function open() {
		adds = true;
		error = '';
		others = (await otherParts(planner.view.id)).fields;
	}
	const run = (summary: string, operation: Operation) => planner.change(summary, [operation], { quiet: true });
	const set = (field: OwnField, value: Value | null) => run('Saved', { type: 'set_field', ...of, field_id: field.id, value });
	const typed = (field: OwnField) => async (text: string) => {
		try {
			return await set(field, readValue(field, text));
		} catch (problem) {
			return (problem as Error).message;
		}
	};
	const choicesOf = (text: string) => [...new Set(text.split(',').map((c) => c.trim()).filter(Boolean))];
	async function add(event: SubmitEvent) {
		event.preventDefault();
		const data = new FormData(event.currentTarget as HTMLFormElement);
		const name = String(data.get('name')).trim();
		if (!name) return void (error = 'Give the field a name.');
		await take({ id: crypto.randomUUID(), name, type, choices: type === 'choice' ? choicesOf(String(data.get('choices'))) : [], on: place, removed: false });
	}
	async function take(field: OwnField) {
		error = (await run(`Added the field ${field.name}`, { type: 'add_field', field })) ?? '';
		if (!error) adds = false;
	}
	function step(at: number, by: number) {
		const before = by < 0 ? fields[at - 1]!.id : (fields[at + 2]?.id ?? null);
		void planner.change('Moved', [{ type: 'move_field', field_id: fields[at]!.id, before }]);
	}
</script>

{#if fields.length || unused.length}
	<div class="own">
		{#each fields as field, i (field.id)}
			{const value = $derived(values?.[field.id])}
			{#if arranges}
				<div class="arrange">
					<Field label="Name of the field" hideLabel value={field.name} onsave={(name) => run('Renamed', { type: 'update_field', field_id: field.id, changes: { name: name.trim() } })} input={{ maxlength: 100 }} />
					<button type="button" class="button icon" aria-label="Move {field.name} up" disabled={i === 0} onclick={() => step(i, -1)}><Icon name="up" /></button>
					<button type="button" class="button icon" aria-label="Move {field.name} down" disabled={i === fields.length - 1} onclick={() => step(i, 1)}><Icon name="down" /></button>
					<button type="button" class="button icon" aria-label="Remove the field {field.name}" onclick={() => planner.change(`Removed the field ${field.name}`, [{ type: 'remove_field', field_id: field.id }])}><Icon name="close" /></button>
				</div>
				{#if field.type === 'choice'}
					<Field label="Choices of {field.name}, with commas" value={field.choices.join(', ')} onsave={(text) => run('Saved', { type: 'update_field', field_id: field.id, changes: { choices: choicesOf(text) } })} input={{ maxlength: 5000 }} />
				{/if}
			{:else if field.type === 'checkbox'}
				<label class="check"><input type="checkbox" checked={value === true} onchange={(e) => planner.change('Saved', [{ type: 'set_field', ...of, field_id: field.id, value: e.currentTarget.checked }])} />{field.name}</label>
			{:else if field.type === 'choice'}
				<div class="field">
					<label for="{uid}-{field.id}">{field.name}</label>
					<select id="{uid}-{field.id}" class="input select" value={value ?? ''} onchange={(e) => planner.change('Saved', [{ type: 'set_field', ...of, field_id: field.id, value: e.currentTarget.value || null }])}>
						<option value="">None</option>
						{#each new Set([...field.choices, ...(typeof value === 'string' ? [value] : [])]) as choice (choice)}<option value={choice}>{choice}</option>{/each}
					</select>
				</div>
			{:else}
				<Field
					label={field.name}
					value={value === undefined ? '' : String(value)}
					onsave={typed(field)}
					input={field.type === 'date' ? { type: 'date' } : field.type === 'number' ? { inputmode: 'decimal' } : field.type === 'link' ? { inputmode: 'url', autocapitalize: 'none', maxlength: 2000 } : { maxlength: 10_000 }}
				/>
			{/if}
		{/each}
		{#if unused.length}
			<div class="unused">
				<p class="muted small">No longer a field here. The values are kept.</p>
				{#each unused as field (field.id)}
					<div class="kept">
						<span><span class="muted small">{field.name}</span>{valueText(field, values![field.id])}</span>
						{#if field.removed && field.on === place}<button type="button" class="button quiet" onclick={() => planner.change(`${field.name} is a field again`, [{ type: 'update_field', field_id: field.id, changes: { removed: false } }])}>Use again<span class="visually-hidden"> {field.name}</span></button>{/if}
						<button type="button" class="button quiet" onclick={() => planner.change(`Cleared ${field.name}`, [{ type: 'set_field', ...of, field_id: field.id, value: null }])}>Clear<span class="visually-hidden"> {field.name}</span></button>
					</div>
				{/each}
			</div>
		{/if}
	</div>
{/if}

{#if adds}
	<form class="new" onsubmit={add} {@attach focusFirst}>
		{#if offered.length}
			<p class="muted small">From your other trips</p>
			<p class="line offered">{#each offered as field (field.id)}<button type="button" class="button" onclick={() => take({ ...field })}>{field.name}</button>{/each}</p>
		{/if}
		<div class="two">
			<div class="field"><label for="{uid}-name">Name</label><input id="{uid}-name" name="name" class="input" maxlength="100" autocomplete="off" placeholder="Such as Breakfast" /></div>
			<div class="field"><label for="{uid}-type">Type</label><select id="{uid}-type" class="input" bind:value={type}>{#each FIELD_TYPES as t (t)}<option value={t}>{TYPE_LABELS[t]}</option>{/each}</select></div>
		</div>
		{#if type === 'choice'}<div class="field"><label for="{uid}-choices">Choices, with commas</label><input id="{uid}-choices" name="choices" class="input" maxlength="5000" autocomplete="off" placeholder="Window, aisle" /></div>{/if}
		<p class="muted small">It shows for {where}.</p>
		{#if error}<p class="problem small" role="alert">{error}</p>{/if}
		<p class="line"><button class="button primary">Add the field</button><button type="button" class="button quiet" onclick={() => (adds = false)}>Cancel</button></p>
	</form>
{:else}
	<p class="line">
		{#if !arranges}<button type="button" class="button quiet add" onclick={open}><Icon name="plus" />Own field</button>{/if}
		{#if fields.length}<button type="button" class="button quiet" aria-pressed={arranges} onclick={() => (arranges = !arranges)}>{arranges ? 'Done' : 'Edit fields'}</button>{/if}
	</p>
{/if}

<style>
	.own,
	.new,
	.unused {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	.new {
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	.two {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.5rem;
	}
	.line {
		display: flex;
		flex-wrap: wrap;
		gap: 0.25rem 0.5rem;
	}
	.add {
		margin-left: -0.5rem;
	}
	.add :global(svg) {
		width: 1rem;
		height: 1rem;
	}
	.arrange,
	.kept {
		display: flex;
		align-items: center;
		gap: 0.25rem;
	}
	.arrange > :global(.field) {
		flex: 1;
		min-width: 0;
	}
	.kept > span {
		display: grid;
		flex: 1;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.unused {
		gap: 0.25rem;
	}
	.select {
		border-color: transparent;
		background-color: var(--fill);
	}
	.check {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: var(--target);
	}
	.check input {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.problem {
		color: var(--danger);
	}
	.offered .button {
		background: var(--surface);
	}
</style>
