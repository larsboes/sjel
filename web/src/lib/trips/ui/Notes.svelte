<script lang="ts">
	import type { Original } from '../model.js';
	import { sourceLink } from '../ticket.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import OwnValues from './OwnValues.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import type { Planner } from './planner.svelte.js';

	let { planner, original }: { planner: Planner; original: Original | null } = $props();
	const plan = $derived(planner.view.plan);
	const locked = $derived(planner.readonly);
	const used = $derived(new Set(plan.days.flatMap((d) => d.items.flatMap((i) => i.source_ids))));
	let writes = $state(false);
</script>

<div class="notes">
	<section class="block">
		<div class="between">
			<h2>Notes</h2>
			{#if !locked && !writes}<button type="button" class="button quiet" onclick={() => (writes = true)}>{plan.notes ? 'Edit' : 'Write'}</button>{/if}
		</div>
		{#if writes && !locked}
			<Field label="Notes of the trip" hideLabel long value={plan.notes} onsave={async (notes) => { const problem = await planner.change('Notes saved', [{ type: 'update_trip', changes: { notes } }], { quiet: true }); if (!problem) writes = false; return problem; }} />
		{:else if plan.notes.trim()}<NoteText of={plan.notes} />
		{:else}<p class="muted">No notes yet.</p>{/if}
	</section>

	{#if Object.keys(plan.custom.values).length}
		<section class="block"><h2>Details</h2><OwnValues custom={plan.custom} values={plan.custom.values} /></section>
	{/if}

	{#if plan.sources.length}
		<section class="block">
			<h2>Sources</h2>
			<ul class="rows" role="list">
				{#each plan.sources as source (source.id)}
					{const link = $derived(sourceLink(source))}
					<li class="source">
						<span>{#if link}<a href={link} rel="noreferrer">{source.title}</a>{:else}{source.title}{/if}{#if source.notes}<span class="muted small">{source.notes}</span>{/if}</span>
						{#if !locked && !used.has(source.id)}<button type="button" class="button icon" aria-label="Remove the source {source.title}" onclick={() => planner.change('Source removed', [{ type: 'remove_source', source_id: source.id }])}><Icon name="close" /></button>{/if}
					</li>
				{/each}
			</ul>
		</section>
	{/if}

	{#if original}
		<section class="block">
			<h2>From the vault</h2>
			<p class="muted small">Everything that the notes held when they were imported. Changes in the app do not touch it.</p>
			{#each original.parts as part, i (i)}
				<details>
					<summary>{part.title}</summary>
					<dl>
						{#each part.fields as field, n (n)}<div><dt>{field.name}</dt><dd>{field.value}</dd></div>{/each}
					</dl>
					{#if part.text.trim()}<pre>{part.text}</pre>{/if}
				</details>
			{/each}
		</section>
	{/if}
</div>

<style>
	.notes {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 2rem;
		max-width: 44rem;
	}
	.between,
	.source {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
	}
	.source > span {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		min-width: 0;
		overflow-wrap: anywhere;
	}
	details {
		border-top: 1px solid var(--line);
	}
	summary {
		min-height: 2.75rem;
		line-height: 2.75rem;
		font-weight: 550;
		cursor: pointer;
	}
	dl {
		display: grid;
		gap: 0.375rem;
		padding-bottom: 0.75rem;
		font-size: 0.9375rem;
	}
	dl div {
		display: grid;
		grid-template-columns: minmax(0, 9rem) minmax(0, 1fr);
		gap: 0 1rem;
	}
	dt {
		color: var(--muted);
	}
	dd {
		overflow-wrap: anywhere;
	}
	pre {
		margin: 0 0 1rem;
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
		font: 0.8125rem/1.55 ui-monospace, Menlo, monospace;
		white-space: pre-wrap;
		overflow-wrap: anywhere;
	}
</style>
