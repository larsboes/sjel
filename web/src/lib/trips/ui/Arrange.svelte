<script lang="ts">
	import { partsOf, type Section } from '../custom.js';
	import type { Operation } from '../model.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import { focusFirst } from './parts.js';
	import type { Planner } from './planner.svelte.js';

	/** The parts beside the plan: their order, which ones show, and own ones. */
	let { planner }: { planner: Planner } = $props();
	const uid = $props.id();
	const custom = $derived(planner.view.plan.custom);
	const parts = $derived(partsOf(custom));
	let adds = $state(false);
	let error = $state('');

	const arrange = (summary: string, order: string[], hidden = custom.hidden) => planner.change(summary, [{ type: 'arrange_sections', order, hidden }]);
	function step(at: number, by: number) {
		const ids = parts.map((p) => p.id);
		ids.splice(at + by, 0, ...ids.splice(at, 1));
		void arrange('Moved', ids);
	}
	const show = (id: string, shows: boolean) => arrange(shows ? 'Shown' : 'Hidden', custom.order, shows ? custom.hidden.filter((h) => h !== id) : [...custom.hidden, id]);
	async function add(event: SubmitEvent) {
		event.preventDefault();
		const data = new FormData(event.currentTarget as HTMLFormElement);
		const title = String(data.get('title')).trim();
		if (!title) return void (error = 'Give the section a name.');
		const operation: Operation = { type: 'add_section', section: { id: crypto.randomUUID(), type: data.get('type') as Section['type'], title } };
		error = (await planner.change(`Added ${title}`, [operation], { quiet: true })) ?? '';
		if (!error) adds = false;
	}
</script>

<details>
	<summary>Sections</summary>
	<div class="body">
		<ul role="list">
			{#each parts as part, i (part.id)}
				<li>
					<label class="show"><input type="checkbox" checked={!part.hidden} onchange={(e) => show(part.id, e.currentTarget.checked)} /><span class={{ 'visually-hidden': part.section }}>{part.section ? `Show ${part.label}` : part.label}</span></label>
					{#if part.section}<Field label="Name of the section" hideLabel value={part.label} onsave={(title) => planner.change('Renamed', [{ type: 'update_section', section_id: part.id, changes: { title: title.trim() } }], { quiet: true })} input={{ maxlength: 60 }} />{/if}
					<button type="button" class="button icon" aria-label="Move {part.label} earlier" disabled={i === 0} onclick={() => step(i, -1)}><Icon name="up" /></button>
					<button type="button" class="button icon" aria-label="Move {part.label} later" disabled={i === parts.length - 1} onclick={() => step(i, 1)}><Icon name="down" /></button>
					{#if part.section}<button type="button" class="button icon" aria-label="Remove {part.label}" onclick={() => planner.change(`Removed ${part.label}`, [{ type: 'remove_section', section_id: part.id }])}><Icon name="remove" /></button>{/if}
				</li>
			{/each}
		</ul>
		<p class="muted small">A hidden section keeps what it holds.</p>
		{#if adds}
			<form onsubmit={add} {@attach focusFirst}>
				<div class="two">
					<div class="field"><label for="{uid}-title">Name</label><input id="{uid}-title" name="title" class="input" maxlength="60" autocomplete="off" placeholder="Such as Paperwork" /></div>
					<div class="field"><label for="{uid}-type">Holds</label><select id="{uid}-type" name="type" class="input"><option value="checklist">A checklist</option><option value="text">A text</option></select></div>
				</div>
				{#if error}<p class="problem small" role="alert">{error}</p>{/if}
				<p class="line"><button class="button primary">Add the section</button><button type="button" class="button quiet" onclick={() => (adds = false)}>Cancel</button></p>
			</form>
		{:else}<div><button type="button" class="button" onclick={() => { adds = true; error = ''; }}>Add a section</button></div>{/if}
	</div>
</details>

<style>
	summary {
		min-height: var(--target);
		line-height: var(--target);
		font-weight: 550;
		cursor: pointer;
	}
	.body,
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	form {
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	li {
		display: flex;
		align-items: center;
		min-height: var(--target);
	}
	li > :global(.field) {
		flex: 1;
		min-width: 0;
	}
	.show {
		display: flex;
		flex: 1;
		align-items: center;
		gap: 0.75rem;
		min-height: var(--target);
	}
	li:has(:global(.field)) .show {
		flex: none;
		width: 2rem;
	}
	.show input {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.two {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.5rem;
	}
	.line {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.problem {
		color: var(--danger);
	}
</style>
