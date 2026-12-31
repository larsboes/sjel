<script lang="ts">
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import LifeTabs from '#lib/life/LifeTabs.svelte';
	import NewGoal from '#lib/life/NewGoal.svelte';
	import { LIFE_COPY } from '#lib/life/offline.js';
	import { keepCopy } from '#lib/trips/ui/offline.js';
	import Notice from '#lib/life/Notice.svelte';
	import Picture from '#lib/life/Picture.svelte';
	import { Saved, upper } from '#lib/life/saved.svelte.js';
	import Steps from '#lib/life/Steps.svelte';
	import type { Goal } from '#lib/server/life/views.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import { formatTime } from '#lib/overview-time.js';
	import { counted } from '#lib/ui/text.js';
	import YearPlan from './YearPlan.svelte';

	let { data } = $props();
	const saved = new Saved();
	/** Also after a change on this page. */
	$effect(() => {
		void data;
		keepCopy(LIFE_COPY);
	});
	let adding = $state(false);
	let planning = $state(false);
	const open = $derived(data.goals.filter((goal) => goal.status === 'open'));
	const focus = $derived(open.filter((goal) => goal.focus));
	const later = $derived([...Map.groupBy(open.filter((goal) => !goal.focus), (goal) => goal.by)]);
	const closed = $derived(data.goals.filter((goal) => goal.status !== 'open'));
	onMount(() => {
		const { deleted } = page.state;
		if (deleted) [saved.message, saved.batch] = [`Deleted “${deleted.name}”.`, deleted.batch];
	});
	/** The picture grows into the page of the goal. Only one element can have the name. */
	const grow = (event: MouseEvent) => ((event.currentTarget as HTMLElement).closest('li')!.querySelector<HTMLElement>('.picture')!.style.viewTransitionName = 'picture');
</script>

<svelte:head><title>Life · Sjel</title></svelte:head>

<div class="page-head">
	<h1>Life</h1>
	<div class="actions">
		<LifeTabs />
		<button type="button" class="button primary icon-only" aria-label="New goal" onclick={() => (adding = true)}><Icon name="plus" /></button>
	</div>
</div>

{#if focus.length}
	<section aria-label="In focus">
		<ul class="focus" role="list">
			{#each focus as goal (goal.id)}
				<li>
					<div class="picture"><Picture id={goal.picture} large /></div>
					<div class="pane">
						{#if goal.area}<p class="muted small">{upper(goal.area)}</p>{/if}
						<h2><a href="/life/goals/{goal.id}" onclick={grow}>{goal.name}</a></h2>
						{#if goal.steps[0] && !goal.steps[0].done}
							<div class="step"><Steps steps={goal.steps.slice(0, 1)} {saved} /></div>
						{:else}
							<p class="muted none">No next step yet</p>
						{/if}
					</div>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if open.length}
	<div class="buttons">
		<button class="button" type="button" onclick={() => { saved.message = ''; planning = true; }}>Plan by year</button>
		{#if open.some((goal) => goal.target)}<a class="button quiet" href="/finance/investments#funding">Compare funding scenarios</a>{/if}
	</div>
{/if}

<ul class="rows" role="list">
	<li class="opens look-back">
		<Icon name="check" />
		<div>
			<a class="name" href="/life/week">Weekly review</a>
			<p class="facts">{data.reviewed ? `Last one ${formatTime(Date.parse(data.reviewed))}` : 'Not done yet'}</p>
		</div>
	</li>
	{#if data.waiting}
		<li class="opens look-back">
			<Icon name="star" />
			<div>
				<a class="name" href="/life/review">Look back at {data.years.ending}</a>
				<p class="facts">{counted(data.waiting, 'goal')} {data.waiting === 1 ? 'needs' : 'need'} an answer</p>
			</div>
		</li>
	{/if}
</ul>

{#if !open.length}
	<section class="panel start">
		<h2>Start with what draws you in</h2>
		<p class="muted">Collect pictures and lines on the board. Later, choose the ones that belong together and make a goal from them.</p>
		<p class="buttons"><a class="button primary" href="/life/board">Open the board</a> <button type="button" class="button" onclick={() => (adding = true)}>Write a goal</button></p>
	</section>
{/if}

{#if data.areas.length}
	<section class="block">
		<h2>Areas</h2>
		<ul class="areas" role="list">
			{#each data.areas as area (area.name)}
				<li>
					<Picture id={area.picture} />
					<a class="pane" href="/life/board?area={encodeURIComponent(area.name)}"><b>{upper(area.name)}</b>{#if area.goals}<span class="muted small">{counted(area.goals, 'goal')}</span>{/if}</a>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#snippet row(goal: Goal)}
	<li class="opens goal">
		<div class="picture thumb"><Picture id={goal.picture} /></div>
		<div>
			<a class="name" href="/life/goals/{goal.id}" onclick={grow}>{goal.name}</a>
			<p class="facts">
				{#if goal.area}<span>{upper(goal.area)}</span>{/if}
				{#if goal.status !== 'open'}<span>{goal.status === 'done' ? 'Done' : 'Let go'}</span>{:else if goal.steps[0] && !goal.steps[0].done}<span>{goal.steps[0].name}</span>{/if}
			</p>
		</div>
	</li>
{/snippet}

{#if later.length}
	<div class="later">
		{#each later as [year, goals] (year)}
			<section class="block">
				<h2 class="number">{year ?? 'Someday'}</h2>
				<ul class="rows" role="list">{#each goals as goal (goal.id)}{@render row(goal)}{/each}</ul>
			</section>
		{/each}
	</div>
{/if}

{#if closed.length}
	<details>
		<summary class="muted">Finished and let go <span class="count">{closed.length}</span></summary>
		<ul class="rows" role="list">{#each closed as goal (goal.id)}{@render row(goal)}{/each}</ul>
	</details>
{/if}

<Notice {saved} />
{#if planning}<YearPlan goals={open} {saved} onclose={() => (planning = false)} />{/if}
{#if adding}<NewGoal areas={data.areas.map(({ name }) => name)} years={data.years} onclose={() => (adding = false)} />{/if}

<style>
	.icon-only {
		width: var(--target);
		padding: 0;
	}
	.actions {
		flex-wrap: nowrap;
	}
	/* One goal at a time on a phone, all of them beside each other where there is room. */
	.focus {
		display: grid;
		grid-auto-flow: column;
		grid-auto-columns: 100%;
		gap: 0.75rem;
		margin: 0 calc(-1 * var(--gutter)) -1.5rem;
		padding: 0 var(--gutter) 1.5rem;
		overflow-x: auto;
		scroll-snap-type: x mandatory;
		scroll-padding-inline: var(--gutter);
		scrollbar-width: none;
	}
	.focus > li {
		position: relative;
		display: flex;
		flex-direction: column;
		justify-content: flex-end;
		min-width: 0;
		min-height: min(26rem, 56svh);
		padding: 0.75rem;
		border-radius: 1.875rem;
		box-shadow: var(--raise);
		scroll-snap-align: start;
	}
	/* The next one shows at the edge, so the row looks like one. */
	.focus:has(> li + li) {
		grid-auto-columns: calc(100% - 1.75rem);
	}
	.focus .picture {
		position: absolute;
		inset: 0;
		border-radius: inherit;
	}
	.focus .pane {
		position: relative;
		display: grid;
		gap: 0.125rem;
		padding: 0.875rem 1rem;
	}
	.focus h2 {
		font-size: 1.5rem;
		letter-spacing: -0.03em;
		line-height: 1.15;
	}
	.focus h2 a {
		color: inherit;
		text-decoration: none;
	}
	/* The link fills the card. The pane is its own box because of the blur, so the link reaches up from there. */
	.focus h2 a::after {
		content: '';
		position: absolute;
		inset: -60svh 0 0;
		border-radius: inherit;
	}
	.focus > li {
		overflow: clip;
	}
	.focus h2 a:focus-visible {
		outline-offset: 4px;
	}
	.step {
		position: relative;
		z-index: 1;
		width: fit-content;
		max-width: 100%;
	}
	.none {
		line-height: 2.75rem;
	}
	.look-back,
	.goal {
		display: flex;
		align-items: center;
		gap: 0.875rem;
	}
	.look-back > :global(svg) {
		color: var(--accent);
	}
	.goal > div:last-child,
	.look-back > div {
		flex: 1;
		min-width: 0;
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.875rem;
		height: 2.875rem;
		border-radius: 0.875rem;
	}
	.start {
		display: grid;
		gap: 0.5rem;
	}
	.buttons {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		padding-top: 0.5rem;
	}
	.areas {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(9.5rem, 100%), 1fr));
		gap: 0.75rem;
	}
	.areas li {
		position: relative;
		display: flex;
		align-items: flex-end;
		height: 7.5rem;
		padding: 0.5rem;
		border-radius: var(--radius);
		box-shadow: var(--raise);
		overflow: clip;
	}
	.areas a {
		position: relative;
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.5rem;
		min-width: 0;
		padding: 0.375rem 0.75rem;
		border-radius: 1.0625rem;
		line-height: 1.3;
		text-decoration: none;
	}
	.areas a::after {
		content: '';
		position: absolute;
		inset: -7.5rem -20rem -0.5rem -0.5rem;
	}
	.areas b {
		font-weight: 600;
	}
	.later {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(22rem, 100%), 1fr));
		align-items: start;
		gap: 1.75rem 1.25rem;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
	@media (width >= 56rem) {
		.focus,
		.focus:has(> li + li) {
			grid-auto-columns: minmax(0, 1fr);
		}
		.focus > li:only-child {
			min-height: 22rem;
		}
	}
</style>
