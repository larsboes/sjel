<script lang="ts">
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import { decodeLife, LIFE_COPY, type LifeCopy } from '#lib/life/offline.js';
	import Picture from '#lib/life/Picture.svelte';
	import { upper } from '#lib/life/saved.svelte.js';
	import CopyNotice from '#lib/ui/CopyNotice.svelte';

	/** Undefined while it is read. Null when this device has none. */
	let copy = $state.raw<LifeCopy | null>();
	let now = $state(0);

	onMount(() => {
		now = Date.now();
		const timer = setInterval(() => (now = Date.now()), 30_000);
		void (async () => {
			// Only what is stored counts here, never a fresh answer.
			const found = 'caches' in window ? await caches.match(LIFE_COPY) : undefined;
			copy = found ? decodeLife(await found.json()) : null;
		})().catch(() => (copy = null));
		return () => clearInterval(timer);
	});
	const groups = $derived.by(() => {
		if (!copy) return [];
		const later = Map.groupBy(copy.goals.filter(({ focus }) => !focus), ({ by }) => by);
		return [{ name: 'In focus', goals: copy.goals.filter(({ focus }) => focus) }, ...[...later].map(([by, goals]) => ({ name: String(by ?? 'Someday'), goals }))].filter(({ goals }) => goals.length);
	});
	/** The address of a goal leads here without a network, and then that goal is open. */
	const wanted = $derived(decodeURIComponent(page.url.hash.slice(1)));
	const show = (box: HTMLElement) => {
		if (box.id === wanted) box.scrollIntoView({ block: 'center' });
	};
</script>

<svelte:head><title>Offline copy · Life · Sjel</title></svelte:head>

{#if copy}
	<CopyNotice savedAt={copy.saved_at} {now} href={wanted ? `/life/goals/${encodeURIComponent(wanted)}` : '/life'} of="Life" />
	<h1>Life</h1>
	{#each groups as { name, goals } (name)}
		<section class="block">
			<h2>{name}</h2>
			<ul class="rows" role="list">
				{#each goals as goal (goal.id)}
					<li id={goal.id} {@attach show}>
						<details open={goal.id === wanted}>
							<summary>
								<span class="thumb"><Picture id={goal.picture} /></span>
								<span class="text"><span class="name">{goal.name}</span><span class="facts">{#if goal.area}<span>{upper(goal.area)}</span>{/if}{#if goal.steps[0]}<span class="step">{goal.steps[0]}</span>{/if}</span></span>
								<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="m8 10 4 4 4-4" /></svg>
							</summary>
							<div class="more">
								{#if goal.steps.length}<h3>Next steps</h3><ul>{#each goal.steps as step}<li>{step}</li>{/each}</ul>{/if}
								{#if goal.why}<h3>Why</h3><p>{goal.why}</p>{/if}
								{#if goal.done_when}<h3>Done when</h3><p>{goal.done_when}</p>{/if}
								{#if !goal.steps.length && !goal.why && !goal.done_when}<p class="muted">Only the name is written down.</p>{/if}
							</div>
						</details>
					</li>
				{/each}
			</ul>
		</section>
	{:else}
		<p class="empty">There was no open goal when this device last reached Sjel.</p>
	{/each}
{:else if copy === undefined}
	<h1>Offline copy</h1>
	<p class="muted">Reading the copy on this device…</p>
	<noscript><p>The offline copy needs JavaScript.</p></noscript>
{:else}
	<h1>No connection</h1>
	<p>This device has no copy of your goals. It gets one when you open Life or Home with a connection.</p>
	<p><a class="button" href="/life" data-sveltekit-reload>Try again</a></p>
{/if}

<style>
	summary {
		display: flex;
		align-items: center;
		gap: 0.875rem;
		cursor: pointer;
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.875rem;
		height: 2.875rem;
		border-radius: 0.875rem;
	}
	.text {
		display: grid;
		flex: 1;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	summary .icon {
		color: var(--muted);
		transition: rotate var(--quick);
	}
	[open] > summary .icon {
		rotate: 180deg;
	}
	.more {
		display: grid;
		gap: 0.25rem;
		padding: 0.75rem 0 0.25rem;
	}
	.more > h3:not(:first-child) {
		margin-top: 0.5rem;
	}
	.more h3 {
		color: var(--muted);
		font-size: 0.875rem;
	}
	.more ul {
		padding: 0;
		list-style: none;
	}
	/* The open goal lists its steps. */
	[open] .step {
		display: none;
	}
	.more p {
		white-space: pre-line;
	}
</style>
