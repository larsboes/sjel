<script lang="ts">
	import type { Planner } from './planner.svelte.js';

	let { planner }: { planner: Planner } = $props();
	const SHOWN = 7000;
	let hidden = $state(0);
	let held = $state(false);
	const notice = $derived(planner.notice && planner.notice.id !== hidden ? planner.notice : undefined);

	// A problem stays until the next change. A pointer or the focus on it keeps the others.
	$effect(() => {
		if (!notice || notice.problem || held) return;
		const { id } = notice;
		const timer = setTimeout(() => (hidden = id), SHOWN);
		return () => clearTimeout(timer);
	});
	/** A sheet is in the top layer, so the message goes there too. */
	function raise(element: HTMLElement) {
		void notice?.id;
		if (!notice) return;
		if (element.matches(':popover-open')) element.hidePopover();
		element.showPopover();
	}
</script>

<div class="visually-hidden" role="status">{notice ? [notice.text, ...notice.details].join('. ') : ''}</div>
<!-- svelte-ignore a11y_no_static_element_interactions (only keeps the message while someone reads it) -->
<div class={['toast', { problem: notice?.problem }]} popover="manual" {@attach raise} hidden={!notice} onpointerenter={() => (held = true)} onpointerleave={() => (held = false)} onfocusin={() => (held = true)} onfocusout={() => (held = false)}>
	{#if notice}
		<p><span>{notice.text}</span>{#if notice.details.length}<span class="details">{notice.details.join(' · ')}</span>{/if}</p>
		{#if notice.undo}<button type="button" onclick={() => { held = false; void planner.undo(); }}>Undo</button>
		{:else}<button type="button" onclick={() => { held = false; hidden = notice.id; }}>Close</button>{/if}
	{/if}
</div>

<style>
	.toast {
		position: fixed;
		inset: auto 0 calc(var(--bar) + 0.75rem);
		width: max-content;
		max-width: min(30rem, 100vw - 2rem);
		margin: 0 auto;
		padding: 0.375rem 0.375rem 0.375rem 1rem;
		border: 0;
		border-radius: var(--radius);
		background: light-dark(#1c2324, #e9eeee);
		color: light-dark(#ffffff, #111617);
		box-shadow: var(--shadow);
		font-size: 0.9375rem;
	}
	.toast:popover-open {
		display: flex;
		align-items: center;
		gap: 0.75rem;
	}
	/* Beside the plan, so it never covers what is being edited. */
	@media (width >= 56rem) {
		.toast {
			inset: auto auto 4.5rem 0.75rem;
			width: 12rem;
			margin: 0;
			padding: 0.5rem 0.875rem 0.375rem;
		}
		.toast:popover-open {
			flex-direction: column;
			align-items: start;
			gap: 0;
		}
		.toast button {
			min-height: 2.25rem;
			margin-left: -0.5rem;
			padding: 0 0.5rem;
		}
	}
	.toast[hidden] {
		display: none;
	}
	p {
		display: grid;
		flex: 1;
		padding: 0.375rem 0;
		line-height: 1.35;
	}
	.details {
		color: light-dark(#c3cfd0, #465154);
		font-size: 0.875rem;
		font-variant-numeric: tabular-nums;
	}
	button {
		min-height: 2.75rem;
		padding: 0 0.875rem;
		border: 0;
		border-radius: var(--radius-small);
		background: none;
		color: light-dark(#7fdcde, #0b6e75);
		font-weight: 600;
		cursor: pointer;
	}
	button:hover {
		background: light-dark(#2b3536, #d7dede);
	}
	button:focus-visible {
		outline-color: currentColor;
	}
</style>
