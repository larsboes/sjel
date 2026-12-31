<script lang="ts">
	import type { Saved } from '#lib/life/saved.svelte.js';
	import type { Deadline } from '#lib/server/life/cards.js';
	import { addDays, daysBetween, formatDuration, localTime, shortDay } from '#lib/trips/time.js';
	import { ZONE } from '#lib/overview-time.js';
	import { formatDay } from '#lib/finance-format.js';

	type Dated = { name: string; href: string; due: string; record: { id: string; revision: string } | null };
	type Props = {
		tasks: Deadline[];
		projects?: Dated[];
		saved: Saved;
		/** Asks for the time of a task that has no estimate. */
		estimate?: boolean;
	};
	let { tasks, projects = [], saved, estimate = false }: Props = $props();
	const uid = $props.id();
	const LIMIT = 5;
	const TIMES = [15, 30, 60, 120, 240];
	const today = () => localTime(Date.now(), ZONE).date;
	/** The weekday helps in the next weeks. A far day needs its year. */
	const day = (due: string) => (Math.abs(daysBetween(today(), due)) < 90 ? shortDay(due) : formatDay(due));

	const change = (task: Deadline, values: Record<string, string>, done: string) => saved.change('tasks', [{ ...task.task!, values }], done);
	const postpone = (task: Deadline, days: number, word: string) => change(task, { due: addDays(today(), days) }, `${word}: “${task.title}”.`);
	const move = (project: Dated, days: number, word: string) => saved.change('projects', [{ ...project.record!, values: { due: addDays(today(), days) } }], `${word}: “${project.name}”.`);
	function pick(menu: string, work: () => unknown) {
		document.getElementById(menu)?.hidePopover();
		void work();
	}
</script>

{#snippet list(rows: Deadline[], from: number)}
	<ul class="rows" role="list">
		{#each rows as task, i (task.url)}
			{const menu = $derived(`${uid}-${from + i}`)}
			<li>
				<a class="name" href={task.url}>{task.title}</a>
				<p class="facts">
					<span>{task.due ? day(task.due) : 'No delivery date'}</span>
					{#if task.minutes}<span>{formatDuration(task.minutes * 60_000)}</span>{/if}
					{#if task.project}<span>{#if task.projectURL}<a href={task.projectURL}>{task.project}</a>{:else}{task.project}{/if}</span>{/if}
					{#if task.goal}<span><a href={task.goal.href}>{task.goal.name}</a></span>{/if}
					{#each task.deliveries as film (film.href)}<span><a href={film.href}>Film · {film.title}</a></span>{/each}
					{#if !task.task}<span>In the vault</span>{/if}
				</p>
				{#if task.task}
					<div class="answers" role="group" aria-label="Answers for {task.title}">
						<button type="button" class="button" disabled={saved.busy} onclick={() => change(task, { status: 'done' }, `Done: “${task.title}”.`)}>Done</button>
						{#if estimate && !task.minutes}
							<select class="button" aria-label="Time for {task.title}" disabled={saved.busy} onchange={({ currentTarget }) => change(task, { minutes: currentTarget.value }, `Time set: “${task.title}”.`)}>
								<option value="">Time?</option>
								{#each TIMES as minutes (minutes)}<option value={minutes}>{formatDuration(minutes * 60_000)}</option>{/each}
							</select>
						{:else}
							<button type="button" class="button" disabled={saved.busy} onclick={() => postpone(task, 1, 'Tomorrow')}>Tomorrow</button>
						{/if}
						<button type="button" class="button" disabled={saved.busy} onclick={() => postpone(task, 7, 'In a week')}>In a week</button>
						<button type="button" class="button icon" popovertarget={menu} aria-label="More answers for {task.title}" disabled={saved.busy}>
							<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 12h.01M12 12h.01M18 12h.01" /></svg>
						</button>
						<div id={menu} class="menu" popover="auto">
							<button type="button" onclick={() => pick(menu, () => change(task, { status: 'idea' }, `An idea again: “${task.title}”.`))}>Make it an idea</button>
							<button type="button" onclick={() => pick(menu, () => change(task, { status: 'cancelled' }, `Cancelled: “${task.title}”.`))}>Cancel the task</button>
						</div>
					</div>
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

{#if tasks.length}{@render list(tasks.slice(0, LIMIT), 0)}{/if}
{#if projects.length}
	<ul class="rows" role="list">
		{#each projects as project (project.href)}
			<li>
				<a class="name" href={project.href}>{project.name}</a>
				<p class="facts"><span>Project</span><span>{day(project.due)}</span></p>
				{#if project.record}
					<div class="answers" role="group" aria-label="Answers for {project.name}">
						<button type="button" class="button" disabled={saved.busy} onclick={() => move(project, 7, 'In a week')}>In a week</button>
						<button type="button" class="button" disabled={saved.busy} onclick={() => move(project, 28, 'In four weeks')}>In four weeks</button>
					</div>
				{/if}
			</li>
		{/each}
	</ul>
{/if}
{#if tasks.length > LIMIT}
	<details>
		<summary>{tasks.length - LIMIT} more</summary>
		{@render list(tasks.slice(LIMIT), LIMIT)}
	</details>
{/if}

<style>
	.name {
		display: inline-block;
	}
	.answers {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: 0.5rem;
	}
	.answers > .button:not(.icon) {
		padding-left: 0.8125rem;
		padding-right: 0.8125rem;
		font-size: 0.875rem;
	}
	.answers > select.button:not(.icon) {
		padding-right: 1.875rem;
		background-color: var(--control);
	}
	.icon svg {
		stroke-width: 3;
	}
	/* The top layer, so that the row of cards does not cut it. */
	.menu {
		position-area: block-end span-inline-start;
		position-try-fallbacks: flip-block, flip-inline;
		inset: auto;
		min-width: 11rem;
		margin: 0.375rem 0;
		padding: 0.375rem;
		border: 0;
		border-radius: 1.25rem;
		background: var(--surface);
		color: var(--text);
		box-shadow: var(--shadow);
	}
	@supports not (position-area: block-end) {
		.menu {
			inset: 0;
			margin: auto;
		}
	}
	.menu button {
		display: block;
		width: 100%;
		min-height: var(--target);
		padding: 0 0.75rem;
		border: 0;
		border-radius: 0.875rem;
		background: none;
		color: inherit;
		text-align: left;
		cursor: pointer;
	}
	.menu button:hover {
		background: var(--fill);
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
</style>
