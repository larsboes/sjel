<script lang="ts">
	import { KIND_ICONS, LIKE_LABELS, type KindIcon, type OwnField, type OwnKind } from '../custom.js';
	import { KINDS, type Kind, type Operation } from '../model.js';
	import Icon from './Icon.svelte';
	import { focusFirst, otherParts } from './parts.js';
	import type { Planner } from './planner.svelte.js';

	type Props = {
		planner: Planner;
		/** The kind to change, or none for a new one. */
		kind?: OwnKind;
		/** What also happens to a new kind, such as giving it to the open item. */
		more?: (kind: OwnKind) => Operation[];
		/** With the kind when it is there now. */
		onclose: (kind?: OwnKind) => void;
	};
	let { planner, kind, more = () => [], onclose }: Props = $props();
	const uid = $props.id();
	// svelte-ignore state_referenced_locally (the form starts with the kind, and the owner changes it)
	let name = $state(kind?.name ?? '');
	// svelte-ignore state_referenced_locally
	let icon = $state<KindIcon>(kind?.icon ?? 'star');
	let like = $state<Kind>('activity');
	let error = $state('');

	let others = $state.raw<{ kinds: OwnKind[]; fields: OwnField[] }>({ kinds: [], fields: [] });
	const known = $derived(new Set(planner.view.plan.custom.kinds.map((k) => k.id)));
	const offered = $derived(others.kinds.filter((k) => !known.has(k.id)));
	$effect(() => {
		if (!kind) void otherParts(planner.view.id).then((parts) => (others = parts));
	});

	async function run(summary: string, operations: Operation[], result?: OwnKind) {
		error = (await planner.change(summary, operations, { quiet: true })) ?? '';
		if (!error) onclose(result);
	}
	const add = (made: OwnKind, fields: OwnField[] = []) =>
		run(`Added the kind ${made.name}`, [{ type: 'add_kind', kind: made }, ...fields.map((field) => ({ type: 'add_field' as const, field })), ...more(made)], made);
	function save(event: SubmitEvent) {
		event.preventDefault();
		if (!name.trim()) error = 'Give the kind a name.';
		else if (kind) void run('Kind changed', [{ type: 'update_kind', kind_id: kind.id, changes: { name: name.trim(), icon } }], kind);
		else void add({ id: crypto.randomUUID(), name: name.trim(), icon, like, removed: false });
	}
</script>

<form class="kind" onsubmit={save} {@attach focusFirst}>
	{#if offered.length}
		<p class="muted small">From your other trips</p>
		<p class="line offered">{#each offered as other (other.id)}<button type="button" class="button" onclick={() => add({ ...other }, others.fields.filter((f) => f.on === other.id))}><Icon name={other.icon} />{other.name}</button>{/each}</p>
	{/if}
	<div class="field"><label for="{uid}-name">Name of the kind</label><input id="{uid}-name" class="input" maxlength="60" autocomplete="off" placeholder="Such as Restaurant" bind:value={name} /></div>
	<fieldset>
		<legend class="small">Icon</legend>
		<div class="icons">{#each KIND_ICONS as value (value)}<label><input type="radio" name="{uid}-icon" {value} bind:group={icon} /><Icon name={value} /><span class="visually-hidden">{value}</span></label>{/each}</div>
	</fieldset>
	{#if kind}<p class="muted small">{LIKE_LABELS[kind.like]}.</p>
	{:else}
		<fieldset>
			<legend class="small">What it does</legend>
			{#each KINDS.toSorted((a, b) => Number(b === 'activity') - Number(a === 'activity')) as value (value)}<label class="like"><input type="radio" name="{uid}-like" {value} bind:group={like} />{LIKE_LABELS[value]}</label>{/each}
		</fieldset>
	{/if}
	{#if error}<p class="problem small" role="alert">{error}</p>{/if}
	<p class="line">
		<button class="button primary">{kind ? 'Save' : 'Add the kind'}</button>
		<button type="button" class="button quiet" onclick={() => onclose()}>Cancel</button>
		{#if kind}<button type="button" class="button danger" onclick={() => run(`Removed the kind ${kind.name}`, [{ type: 'remove_kind', kind_id: kind.id }])}>Remove</button>{/if}
	</p>
	{#if kind}<p class="muted small">After a removal, entries that have this kind keep it.</p>{/if}
</form>

<style>
	.kind {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	fieldset {
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	legend {
		padding: 0;
		color: var(--muted);
	}
	.icons {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(var(--target), 1fr));
	}
	.icons label {
		position: relative;
		display: grid;
		place-items: center;
		min-height: var(--target);
		border-radius: 0.5rem;
		color: var(--muted);
	}
	.icons input {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	.icons label:has(:checked) {
		background: var(--surface);
		color: var(--accent);
	}
	.icons label:has(:focus-visible) {
		outline: 2px solid var(--accent);
	}
	.like {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: var(--target);
	}
	.like input {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.line {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.problem {
		color: var(--danger);
	}
	.offered .button {
		background: var(--surface);
	}
</style>
