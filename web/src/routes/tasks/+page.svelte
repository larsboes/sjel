<script lang="ts">
	import { untrack } from 'svelte';
	import { goto, refreshAll, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import { send } from '#lib/records/send.js';
	import type { TaskRow } from '#lib/server/overview/tasks.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Filters from '#lib/ui/Filters.svelte';
	import { matcher } from '#lib/ui/filter.js';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const project = $derived(get('project'));
	const all = $derived(data.groups.flatMap(({ tasks }) => tasks));
	const projects = $derived([...new Set([...all.map((t) => t.project), project])].filter(Boolean).sort((a, b) => a.localeCompare(b, 'en')));
	const goalOf = (record: TaskRow['record']) => (record ? data.goals[record.id] : undefined);
	const found = $derived.by(() => {
		const matches = matcher(search);
		const keep = ({ title, project: of, record }: TaskRow) => (!project || of === project) && matches(title, of, goalOf(record)?.name ?? '');
		return data.groups.map(({ name, tasks }) => ({ name, tasks: tasks.filter(keep) })).filter(({ tasks }) => tasks.length);
	});
	const count = $derived(found.reduce((n, { tasks }) => n + tasks.length, 0));
	let sheet = $state<ReturnType<typeof RecordForm>>();
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			sheet?.open();
			replaceState('', {});
		});
	});
	let busy = $state('');
	/** An idea becomes a task and keeps its ID, so its links stay. */
	async function start(idea: (typeof data.ideas)[number]) {
		if (busy) return;
		busy = idea.id;
		const answer = await send<{ batch: string }>('PATCH', `/api/records/tasks/${encodeURIComponent(idea.id)}`, { revision: idea.revision, values: { status: 'open' } });
		busy = '';
		const failed = 'problem' in answer;
		message = failed ? answer.problem : `“${idea.title}” is a task now.`;
		batch = failed ? '' : answer.done.batch;
		if (!failed) await refreshAll();
	}
	const deleted = $derived(page.state.deleted);
	let message = $derived(deleted ? `Deleted “${deleted.name}”.` : '');
	let batch = $derived(deleted?.batch ?? '');
</script>

<svelte:head><title>Tasks · Sjel</title></svelte:head>

<div class="block">
	<div class="page-head">
		<h1>Tasks</h1>
		<button type="button" class="button primary icon" aria-label="New task" onclick={() => sheet?.open()}><Icon name="plus" /></button>
	</div>
	<Undo bind:message bind:batch />
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
</div>

{#if all.length}
	<Filters label="Search tasks" {search} name="filter" legend="Filter" options={[]} selected="" tight narrowed={!!(search || project)} result="{count} of {counted(all.length, 'task')}">
		{#snippet more()}
			<select name="project" aria-label="Project" value={project}>
				<option value="">All projects</option>
				{#each projects as name (name)}<option value={name}>{name}</option>{/each}
			</select>
		{/snippet}
	</Filters>
{/if}
<div class="block"><TaskRows groups={found} goals={data.goals} empty={all.length ? 'Nothing matches.' : 'No open tasks.'} /></div>

{#if data.ideas.length}
	<section class="panel" aria-labelledby="ideas">
		<h2 id="ideas">Ideas <span class="count">{data.ideas.length}</span></h2>
		<ul class="rows" role="list">
			{#each data.ideas as idea (idea.id)}
				<li class="row tight opens">
					<a class="name" href={idea.href}>{idea.title}</a>
					<span class="facts">
						{#if idea.project}<span>{idea.project}</span>{/if}
						<button type="button" class="button quiet above" disabled={busy === idea.id} aria-label="Make “{idea.title}” a task" onclick={() => start(idea)}>Make a task</button>
					</span>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if data.closed.length}
	<details>
		<summary>Finished <span class="count">{data.closed.length}</span></summary>
		<ul class="rows" role="list">
			{#each data.closed as task (task.href)}
				<li class="row opens">
					<a class="name" href={task.href}>{task.title}</a>
					<span class="facts">
						{#if task.status === 'cancelled'}<span>Cancelled</span>{/if}
						{#if task.project}<span>{task.project}</span>{/if}
					</span>
				</li>
			{/each}
		</ul>
	</details>
{/if}

<RecordForm bind:this={sheet} kind="tasks" one="task" form={data.form} preset={project ? { project } : {}} saved={({ id }) => goto(`/tasks/${id}`)} />

<style>
	/* Over the link that fills the row. */
	.above {
		position: relative;
		z-index: 1;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
</style>
