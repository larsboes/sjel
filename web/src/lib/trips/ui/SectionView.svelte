<script lang="ts">
	import type { Entry, Section } from '../custom.js';
	import type { Operation } from '../model.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import type { Planner } from './planner.svelte.js';

	/** A section that the owner made: a checklist or a text. */
	let { planner, section }: { planner: Planner; section: Section } = $props();
	const uid = $props.id();
	const locked = $derived(planner.readonly);
	let edits = $state(false);
	let text = $state('');
	const done = $derived(section.entries.filter((e) => e.done).length);

	const run = (summary: string, operation: Operation, quiet = false) => planner.change(summary, [operation], { quiet });
	const update = (entry: Entry, changes: Partial<Omit<Entry, 'id'>>, quiet = false) =>
		run('Saved', { type: 'update_entry', section_id: section.id, entry_id: entry.id, changes }, quiet);
	async function add(event: SubmitEvent) {
		event.preventDefault();
		const typed = text.trim();
		if (!typed) return;
		text = '';
		if (await run(`Added ${typed}`, { type: 'add_entry', section_id: section.id, entry: { id: crypto.randomUUID(), text: typed, done: false } })) text ||= typed;
	}
	async function saveText(value: string) {
		const problem = await run('Saved', { type: 'update_section', section_id: section.id, changes: { text: value } }, true);
		if (!problem) edits = false;
		return problem;
	}
</script>

<section class="block">
	<div class="between">
		<h2>{section.title}{#if section.entries.length}&nbsp;<span class="muted number">{done}/{section.entries.length}</span>{/if}</h2>
		{#if !locked && (section.type === 'checklist' ? section.entries.length : !edits)}
			<button type="button" class="button quiet" onclick={() => (edits = !edits)}>{section.type === 'text' ? (section.text ? 'Edit' : 'Write') : edits ? 'Done' : 'Edit list'}</button>
		{/if}
	</div>
	{#if section.type === 'text'}
		{#if edits && !locked}<Field label={section.title} hideLabel long value={section.text} onsave={saveText} />
		{:else if section.text.trim()}<NoteText of={section.text} />
		{:else}<p class="muted">Nothing here yet.</p>{/if}
	{:else}
		<ul role="list">
			{#each section.entries as entry (entry.id)}
				<li class={{ done: entry.done }}>
					{#if edits && !locked}
						<Field label="Line" hideLabel value={entry.text} onsave={(value) => update(entry, { text: value.trim() }, true)} input={{ maxlength: 1000 }} />
						<button type="button" class="button icon" aria-label="Remove {entry.text}" onclick={() => run(`Removed ${entry.text}`, { type: 'remove_entry', section_id: section.id, entry_id: entry.id })}><Icon name="close" /></button>
					{:else}<label><input type="checkbox" checked={entry.done} disabled={locked} onchange={(e) => update(entry, { done: e.currentTarget.checked })} /><span>{entry.text}</span></label>{/if}
				</li>
			{/each}
		</ul>
		{#if !locked}
			<form onsubmit={add}>
				<label class="visually-hidden" for="{uid}-add">Add to {section.title}</label>
				<input id="{uid}-add" class="input" maxlength="1000" autocomplete="off" enterkeyhint="done" placeholder="Add a line" bind:value={text} />
				<button class="button">Add</button>
			</form>
		{:else if !section.entries.length}<p class="muted">Nothing here yet.</p>{/if}
	{/if}
</section>

<style>
	.block {
		max-width: 44rem;
	}
	.between {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		min-height: var(--target);
	}
	h2 {
		min-width: 0;
		overflow-wrap: anywhere;
	}
	li {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: var(--target);
	}
	li > :global(.field) {
		flex: 1;
		min-width: 0;
	}
	li label {
		display: flex;
		flex: 1;
		align-items: center;
		gap: 0.75rem;
		min-width: 0;
		min-height: var(--target);
		overflow-wrap: anywhere;
	}
	li input[type='checkbox'] {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.done span {
		color: var(--muted);
		text-decoration: line-through;
	}
	form {
		display: flex;
		gap: 0.5rem;
	}
	form .input {
		flex: 1;
		min-width: 0;
	}
</style>
