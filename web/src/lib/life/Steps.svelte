<script lang="ts">
	import Icon from '#lib/trips/ui/Icon.svelte';
	import type { Step } from '#lib/server/life/views.js';
	import type { Saved } from './saved.svelte.js';

	/** Steps of a goal with a tick. `open` leads to the task. */
	let { steps, saved, open = false }: { steps: Step[]; saved: Saved; open?: boolean } = $props();

	async function tick(step: Step, box: HTMLInputElement) {
		const done = box.checked;
		const ok = await saved.change('tasks', [{ id: step.id, revision: step.revision, values: { status: done ? 'done' : 'open' } }], done ? `Done: “${step.name}”.` : 'Open again.');
		if (!ok) box.checked = !done;
	}
	/** The one in progress is the next step, here and on the iPhone. So the others of this goal wait again. */
	const next = (step: Step) =>
		saved.change('tasks', [
			{ id: step.id, revision: step.revision, values: { status: 'doing' } },
			...steps.filter(({ id, doing }) => doing && id !== step.id).map(({ id, revision }) => ({ id, revision, values: { status: 'open' } }))
		], `Next: “${step.name}”. It is in progress now.`);
</script>

<ul role="list">
	{#each steps as step, i (step.id)}
		<li class={{ done: step.done }}>
			<label>
				<input type="checkbox" checked={step.done} disabled={saved.busy} aria-label="Finish {step.name}" onchange={({ currentTarget }) => tick(step, currentTarget)} />
				<span class="tick"><Icon name="check" /></span>
				{#if !open}<span class="words">{step.name}</span>{/if}
			</label>
			{#if open}<a class="words" href={step.href}>{step.name}</a>{/if}
			{#if open && i && !step.done}<button type="button" class="button icon quiet" disabled={saved.busy} aria-label="Make “{step.name}” the next step" title="Make it next" onclick={() => next(step)}><Icon name="up" /></button>{/if}
		</li>
	{/each}
</ul>

<style>
	li,
	label {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-width: 0;
		min-height: 2.75rem;
	}
	label {
		cursor: pointer;
	}
	input {
		position: absolute;
		opacity: 0;
		pointer-events: none;
	}
	.tick {
		display: grid;
		flex: none;
		place-items: center;
		width: 1.625rem;
		height: 1.625rem;
		border: 1.75px solid currentColor;
		border-radius: 50%;
		transition: background-color var(--quick);
	}
	.tick :global(svg) {
		width: 1rem;
		height: 1rem;
		stroke-width: 2.75;
		opacity: 0;
		scale: 0.5;
		transition:
			scale var(--spring),
			opacity var(--quick);
	}
	input:checked + .tick {
		border-color: transparent;
		background: var(--accent);
		color: var(--on-accent);
	}
	input:checked + .tick :global(svg) {
		opacity: 1;
		scale: 1;
	}
	input:focus-visible + .tick {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	.words {
		min-width: 0;
		overflow-wrap: anywhere;
	}
	a {
		flex: 1;
		padding-block: 0.625rem;
		color: inherit;
		text-decoration: none;
	}
	a:hover {
		color: var(--accent);
	}
	.done .words {
		color: var(--muted);
		text-decoration: line-through;
	}
</style>
