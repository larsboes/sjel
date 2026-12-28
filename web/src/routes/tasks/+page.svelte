<script lang="ts">
	import { untrack } from 'svelte';
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Filters from '#lib/ui/Filters.svelte';
	import { matcher } from '#lib/ui/filter.js';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const project = $derived(get('project'));
	const projects = $derived([...new Set([...data.tasks.map((t) => t.project), project])].filter(Boolean).sort((a, b) => a.localeCompare(b, 'en')));
	const found = $derived.by(() => {
		const matches = matcher(search);
		return data.tasks.filter((t) => (!project || t.project === project) && matches(t.title, t.project));
	});
	let sheet = $state<ReturnType<typeof RecordForm>>();
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			sheet?.open();
			replaceState('', {});
		});
	});
	const deleted = $derived(page.state.deleted);
	let message = $derived(deleted ? `Deleted “${deleted.name}”.` : '');
	let batch = $derived(deleted?.batch ?? '');
</script>

<svelte:head><title>Tasks · Sjel</title></svelte:head>

<div class="block">
	<div class="page-head">
		<h1>Tasks</h1>
		<button type="button" class="button primary" onclick={() => sheet?.open()}>New task</button>
	</div>
	<Undo bind:message bind:batch />
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
</div>

{#if data.tasks.length}
	<Filters label="Search tasks" {search} name="filter" legend="Filter" options={[]} selected="" result="{found.length} of {counted(data.tasks.length, 'task')}">
		{#snippet more()}
			<select name="project" aria-label="Project" value={project}>
				<option value="">All projects</option>
				{#each projects as name (name)}<option value={name}>{name}</option>{/each}
			</select>
		{/snippet}
	</Filters>
{/if}
<div class="block"><TaskRows tasks={found} empty={data.tasks.length ? 'Nothing matches.' : 'No open tasks.'} /></div>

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
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
</style>
