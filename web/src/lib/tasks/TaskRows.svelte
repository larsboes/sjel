<script lang="ts">
	import Notice from '#lib/life/Notice.svelte';
	import Picture from '#lib/life/Picture.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import type { TaskRow } from '#lib/server/overview/tasks.js';
	import { ZONE } from '#lib/overview-time.js';
	import { dayInYear, localTime } from '#lib/trips/time.js';
	import { EVERY } from './repeat.js';
	import Icon from '#lib/trips/ui/Icon.svelte';

	type Props = {
		tasks: TaskRow[];
		/** The goal of each task that is a step of one, by the ID of the task. */
		goals?: Record<string, { name: string; picture: string }>;
		/** Behind **Show more**. */
		rest?: TaskRow[];
		/** The sentence without a task. */
		empty?: string;
		/** Off on the page of one project. */
		projects?: boolean;
		/** The page says what happened. Without it, the list does. */
		saved?: Saved;
		/** Opens the quick changes of a task. */
		onchange?: (task: TaskRow) => void;
		/** The IDs that the owner chose. With it, a row is a choice and no link. */
		chosen?: Set<string>;
	};
	let { tasks, goals = {}, rest = [], empty = '', projects = true, saved, onchange, chosen }: Props = $props();
	const own = new Saved();
	const today = localTime(Date.now(), ZONE).date;
	const at = $derived(saved ?? own);

	async function finish(task: TaskRow, box: HTMLInputElement) {
		if (!(await at.change('tasks', [{ ...task.record!, values: { status: 'done' } }], `Done: “${task.title}”.`))) box.checked = false;
	}
	function choose(id: string) {
		if (!chosen!.delete(id)) chosen!.add(id);
	}
</script>

{#snippet list(rows: TaskRow[])}
	<ul class="rows" role="list">
		{#each rows as task (task.href)}
			{const goal = $derived(task.record ? goals[task.record.id] : undefined)}
			<li class={['opens', { chosen: task.record && chosen?.has(task.record.id) }]}>
				{#if task.record && chosen}
					<label class="tick whole"><input type="checkbox" class="round" aria-label="Choose {task.title}" checked={chosen.has(task.record.id)} onchange={() => choose(task.record!.id)} /></label>
				{:else if task.record}
					<label class="tick"><input type="checkbox" aria-label="Finish {task.title}" disabled={at.busy} onchange={({ currentTarget }) => finish(task, currentTarget)} /></label>
				{/if}
				<div>
					{#if chosen}<span class="name">{task.title}</span>{:else}<a class="name" href={task.href}>{task.title}</a>{/if}
					<p class="facts">
						{#if projects && task.project}<span>{task.project}</span>{/if}
						{#if goal}<span>{goal.name}</span>{/if}
						{#if task.doing}<span>Doing</span>{/if}
						{#if task.day}<span class={{ overdue: task.overdue }}>{task.overdue ? 'Overdue · ' : ''}{task.due === 'Today' ? task.due : dayInYear(task.day, today)}</span>{/if}
						{#if task.repeat}<span>{EVERY[task.repeat]}</span>{/if}
						{#if !task.record}<span>In the vault</span>{/if}
					</p>
				</div>
				{#if goal?.picture}<div class="thumb"><Picture id={goal.picture} /></div>{/if}
				{#if task.record && onchange && !chosen}
					<button type="button" class="button icon more" aria-label="Change {task.title}" onclick={() => onchange(task)}><Icon name="more" /></button>
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

{#if tasks.length}
	{@render list(tasks)}
	{#if rest.length}
		<details>
			<summary>Show {rest.length} more</summary>
			{@render list(rest)}
		</details>
	{/if}
{:else if empty}
	<p class="muted">{empty}</p>
{/if}
{#if !saved}<Notice saved={own} />{/if}

<style>
	ul {
		container-type: inline-size;
	}
	li {
		display: flex;
		align-items: center;
	}
	li > div:not(.thumb) {
		flex: 1;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	/* Large text: the name takes the line, and the picture and the button go below it. */
	@container (width < 15rem) {
		li {
			flex-wrap: wrap;
			justify-content: end;
		}
		li > div:not(.thumb) {
			flex-basis: calc(100% - var(--target));
		}
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.5rem;
		height: 2.5rem;
		margin: -0.25rem 0 -0.25rem 0.75rem;
		border-radius: 0.75rem;
	}
	/* Over the link that fills the row, with room for a finger. */
	.tick {
		z-index: 1;
		display: grid;
		flex: none;
		place-items: center;
		width: var(--target);
		height: var(--target);
		margin: -0.5rem 0.125rem -0.5rem -0.75rem;
		cursor: pointer;
	}
	.tick input {
		width: 1.25rem;
		height: 1.25rem;
		accent-color: var(--accent);
	}
	/* A choice is no finished task, so it looks different and the whole row takes it. */
	.whole::after {
		content: '';
		position: absolute;
		inset: 0;
	}
	.tick .round {
		z-index: 1;
		appearance: none;
		margin: 0;
		border: 1.75px solid var(--control-line);
		border-radius: 50%;
		background: var(--surface);
	}
	.tick .round:checked {
		border-color: var(--accent);
		background: radial-gradient(circle, var(--accent) 52%, transparent 56%), var(--surface);
	}
	.more {
		z-index: 1;
		flex: none;
		margin: -0.5rem -0.625rem -0.5rem 0.25rem;
	}
	.more :global(svg) {
		stroke-width: 3;
	}
	/* With a mouse the button waits until the row matters. */
	@media (hover: hover) {
		li:not(:hover, :focus-within) .more {
			opacity: 0;
		}
	}
	.overdue {
		color: var(--warn);
		font-weight: 550;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
</style>
