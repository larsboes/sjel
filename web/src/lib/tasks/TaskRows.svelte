<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import Undo from '#lib/records/Undo.svelte';
	import Picture from '#lib/life/Picture.svelte';
	import { send } from '#lib/records/send.js';
	import type { TaskRow } from '#lib/server/overview/tasks.js';

	type Props = {
		tasks?: TaskRow[];
		/** Instead of `tasks`: lists with a heading each. */
		groups?: { name: string; tasks: TaskRow[] }[];
		/** The goal of each task that is a step of one, by the ID of the task. */
		goals?: Record<string, { name: string; picture: string }>;
		/** Behind **Show more**. */
		rest?: TaskRow[];
		/** The sentence without a task. */
		empty: string;
		/** Off on the page of one project. */
		projects?: boolean;
	};
	let { tasks = [], groups = [], goals = {}, rest = [], empty, projects = true }: Props = $props();
	let message = $state('');
	let batch = $state('');
	let busy = $state('');

	async function finish(task: TaskRow, box: HTMLInputElement) {
		const { id, revision } = task.record!;
		busy = id;
		batch = '';
		const answer = await send<{ batch: string }>('PATCH', `/api/records/tasks/${id}`, { revision, values: { status: 'done' } });
		busy = '';
		if ('problem' in answer) {
			box.checked = false;
			message = answer.problem;
			return;
		}
		message = `Done: “${task.title}”.`;
		batch = answer.done.batch;
		await refreshAll();
	}
</script>

{#snippet list(rows: TaskRow[])}
	<ul class="rows" role="list">
		{#each rows as task (task.href)}
			{const goal = $derived(task.record ? goals[task.record.id] : undefined)}
			<li class="opens">
				{#if task.record}
					<label class="tick"><input type="checkbox" aria-label="Finish {task.title}" disabled={busy === task.record.id} onchange={({ currentTarget }) => finish(task, currentTarget)} /></label>
				{/if}
				<div>
					<a class="name" href={task.href}>{task.title}</a>
					<p class="facts">
						{#if projects && task.project}<span>{task.project}</span>{/if}
						{#if goal}<span>{goal.name}</span>{/if}
						{#if task.doing}<span>Doing</span>{/if}
						{#if task.due}<span class={{ overdue: task.overdue }}>{task.overdue ? 'Overdue · ' : ''}{task.due}</span>{/if}
						{#if !task.record}<span>In the vault</span>{/if}
					</p>
				</div>
				{#if goal?.picture}<div class="thumb"><Picture id={goal.picture} /></div>{/if}
			</li>
		{/each}
	</ul>
{/snippet}

<Undo bind:message bind:batch />
{#if groups.length}
	{#each groups as { name, tasks } (name)}
		<section class="block" aria-label={name}>
			<h2>{name} <span class="count">{tasks.length}</span></h2>
			{@render list(tasks)}
		</section>
	{/each}
{:else if tasks.length}
	{@render list(tasks)}
	{#if rest.length}
		<details>
			<summary>Show {rest.length} more</summary>
			{@render list(rest)}
		</details>
	{/if}
{:else}
	<p class="muted">{empty}</p>
{/if}

<style>
	section + section {
		margin-top: 1.25rem;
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
