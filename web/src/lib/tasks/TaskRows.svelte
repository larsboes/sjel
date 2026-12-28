<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import Undo from '#lib/records/Undo.svelte';
	import { send } from '#lib/records/send.js';
	import type { TaskRow } from '#lib/server/overview/tasks.js';

	type Props = {
		tasks: TaskRow[];
		/** Behind **Show more**. */
		rest?: TaskRow[];
		/** The sentence without a task. */
		empty: string;
		/** Off on the page of one project. */
		projects?: boolean;
	};
	let { tasks, rest = [], empty, projects = true }: Props = $props();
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
			<li class="opens">
				{#if task.record}
					<label class="tick"><input type="checkbox" aria-label="Finish {task.title}" disabled={busy === task.record.id} onchange={({ currentTarget }) => finish(task, currentTarget)} /></label>
				{/if}
				<div>
					<a class="name" href={task.href}>{task.title}</a>
					<p class="facts">
						{#if projects && task.project}<span>{task.project}</span>{/if}
						{#if task.doing}<span>Doing</span>{/if}
						{#if task.due}<span class={{ overdue: task.overdue }}>{task.overdue ? 'Overdue · ' : ''}{task.due}</span>{/if}
						{#if !task.record}<span>In the vault</span>{/if}
					</p>
				</div>
			</li>
		{/each}
	</ul>
{/snippet}

<Undo bind:message bind:batch />
{#if tasks.length}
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
	li {
		display: flex;
		align-items: center;
	}
	li > div {
		flex: 1;
		min-width: 0;
		overflow-wrap: anywhere;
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
