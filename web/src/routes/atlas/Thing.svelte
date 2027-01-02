<script lang="ts">
	// One thing on the map: a link that selects it. Its look and its spoken name follow from the view.
	import type { Entity } from '#lib/atlas/types.js';
	import { STATES, type State } from '#lib/atlas/live.js';
	import type { View } from '#lib/atlas/view.js';
	import Shape, { isForm } from './Shape.svelte';

	let {
		entity,
		shown,
		href,
		state,
		shape = false
	}: {
		entity: Entity;
		shown: View;
		href: string;
		/** How it is now, when somebody measures it. */
		state?: State;
		/** Put the form of its kind before the name. */
		shape?: boolean;
	} = $props();

	const mark = $derived(shown.marks.get(entity.id));
	const steps = $derived(shown.numbers.get(entity.id));
	const strong = $derived(shown.strong?.id === entity.id);
	const lit = $derived(shown.lit?.has(entity.id) ?? false);
</script>

<a
	class={['thing', { lit, near: shown.near.has(entity.id), strong, dim: shown.lit && !lit, past: entity.past }]}
	data-id={entity.id}
	data-mark={mark}
	aria-current={strong ? 'true' : undefined}
	{href}
>
	{#if steps}
		<span class="visually-hidden">Step {steps.join(' and ')}:</span>
		{#each steps as step (step)}<span class={['step', { now: step === shown.story?.step }]} aria-hidden="true">{step}</span>{/each}
	{:else if mark === 'stops' || mark === 'loses'}
		<Shape form={mark} />
	{:else if shape && isForm(entity.kind)}
		<Shape form={entity.kind} />
	{/if}
	<span class="name">{entity.name}{#if state && !mark}&nbsp;<span class={['now', 'state-' + state]}><Shape form={state} /><span class="visually-hidden">, {STATES[state]}</span></span>{/if}</span>
	{#if mark === 'off'}<span class="off"><span class="visually-hidden">, </span>Off</span>{/if}
	{#if mark === 'stops'}<span class="visually-hidden">, stops</span>{/if}
	{#if mark === 'loses'}<span class="visually-hidden">, loses something</span>{/if}
</a>

<style>
	.thing {
		display: flex;
		align-items: center;
		flex-wrap: wrap;
		gap: 0 0.4rem;
		min-height: 1.65rem;
		padding: 0.15rem 0.55rem;
		border: 1px solid transparent;
		border-radius: 0.6rem;
		font-size: 0.8125rem;
		line-height: 1.25;
		text-decoration: none;
		color: inherit;
	}

	/* Marks go to the next line before the name breaks inside a word. */
	.name {
		flex: 1 1 0;
		min-width: min-content;
		text-wrap: balance;
	}

	.thing :global(svg) {
		color: var(--form);
	}

	.now :global(svg) {
		display: inline;
		margin-inline-start: 0.15rem;
	}

	.thing:hover {
		background: var(--accent-soft);
	}

	.lit {
		background: var(--surface);
		border-color: var(--outline);
		font-weight: 500;
	}

	/* Connected, but not a part of it. */
	.near {
		background: none;
		font-weight: 400;
	}

	.dim,
	.past {
		color: var(--muted);
	}

	.strong {
		border-color: var(--accent);
		box-shadow: 0 0 0 1px var(--accent);
	}

	.lit :global(svg) {
		color: var(--accent);
	}

	.off {
		margin-inline-start: auto;
		font-size: 0.75rem;
		color: var(--muted);
	}

	[data-mark='off'] {
		border: 1px dashed var(--muted);
		box-shadow: none;
	}

	[data-mark='stops'] .name {
		text-decoration: line-through;
	}

	[data-mark='stops'] :global(svg) {
		color: var(--alarm);
	}

	[data-mark='loses'] :global(svg) {
		color: var(--attention);
	}

	.step {
		display: inline-grid;
		place-items: center;
		flex: none;
		width: 1.1rem;
		height: 1.1rem;
		border-radius: 50%;
		border: 1px solid var(--accent);
		color: var(--accent);
		font-size: 0.75rem;
		font-weight: 600;
		font-variant-numeric: tabular-nums;
	}

	.step.now {
		background: var(--accent);
		color: var(--on-accent);
	}

	@media (prefers-reduced-motion: no-preference) {
		.thing {
			transition: 140ms cubic-bezier(0.2, 0, 0, 1);
			transition-property: background-color, border-color, box-shadow, color;
		}
	}

	@media (pointer: coarse) {
		.thing {
			min-height: 2.75rem;
			font-size: 1rem;
		}
	}

	@container atlas (width < 55rem) {
		.thing {
			min-height: 2.75rem;
			font-size: 1rem;
		}
	}

	@media (prefers-contrast: more) {
		.lit {
			border-color: currentColor;
		}
	}

	@media (forced-colors: active) {
		.strong {
			outline: 2px solid Highlight;
		}
	}
</style>
