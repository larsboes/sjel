<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import ChangeTasks from '#lib/tasks/ChangeTasks.svelte';
	import type { TaskRow } from '#lib/server/overview/tasks.js';
	import { send } from '#lib/records/send.js';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import { clientPage } from '#lib/explore/folders.js';
	import DataAge from '#lib/ui/DataAge.svelte';
	import DataAges from '#lib/ui/DataAges.svelte';
	import Activity from '../../Activity.svelte';
	import Findings from '../../Findings.svelte';
	import Overview from '../../Overview.svelte';
	import PlanRow from '../../PlanRow.svelte';
	import RepositoryRow from '../../RepositoryRow.svelte';
	import Templates from '../../Templates.svelte';
	import EditText from '#lib/note/EditText.svelte';
	import NextStep from './NextStep.svelte';
	import Tools from './Tools.svelte';

	let { data } = $props();
	const plan = $derived(data.plan);
	const { stored, work } = $derived(data);
	let sheet = $state<ReturnType<typeof RecordForm>>();
	let edit = $state<ReturnType<typeof RecordForm>>();
	const notice = new Saved();
	let changing = $state.raw<TaskRow[]>([]);
	const suggested = $derived(data.form.find(({ name }) => name === 'project') as { suggest?: string[] } | undefined);

	/** The step of a record is saved at once. The one of a note waits for the Mac. */
	async function saveStep(next: string | null): Promise<string> {
		const answer = stored
			? await send<{ batch: string }>('PATCH', `/api/records/projects/${stored.id}`, { revision: stored.revision, values: { next } })
			: await send<{ batch?: string }>('POST', '/api/projects/next', { note: data.step.note, was: data.step.was, next });
		if ('problem' in answer) {
			if (!answer.stale) return answer.problem;
			await refreshAll();
			return 'This changed in the meantime, so nothing was saved yet.';
		}
		if (stored) [notice.message, notice.batch] = answer.done.batch ? ['Saved.', answer.done.batch] : ['Nothing was different.', ''];
		await refreshAll();
		return '';
	}
	async function saved(result: { batch: string; name: string; deleted: boolean }) {
		if (result.deleted) return goto('/projects', { state: { deleted: { name: result.name, batch: result.batch } } });
		[notice.message, notice.batch] = [result.batch ? 'Saved.' : 'Nothing was different.', result.batch];
		await refreshAll();
	}
	/** It is next, so the task stands under **Next**. */
	const makeTask = (name: string) => notice.add('tasks', { id: crypto.randomUUID(), name, values: { project: plan.name, priority: 'soon' } }, `Added “${name}”.`);
</script>

<svelte:head><title>{plan.name} · Projects · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/projects">Projects</a>{#if data.client}{' · '}<a href={clientPage(data.client)}>{data.client}</a>{/if}</p>
	{#if stored}
		<div class="page-head">
			<h1>{plan.name}</h1>
			<button type="button" class="button" aria-label="Edit the project" onclick={() => edit?.open()}>Edit</button>
		</div>
	{:else}<h1>{plan.name}</h1>{/if}
	{#if plan.summary}<p>{plan.summary}</p>{/if}
	{#if plan.status !== 'active' || stored}
		<p class="facts">
			{#if plan.status !== 'active'}<span class="tag">{plan.status}</span>{/if}
			{#if data.goal}<a href={data.goal.href}>{data.goal.name}</a>{/if}
			{#if data.priority}<span>Priority {data.priority}</span>{/if}
			{#if data.due}<span>Due {data.due}</span>{/if}
		</p>
	{/if}
	{#if data.age && data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
	{#if work?.ages.length}<DataAges of={work.ages} />{/if}
</div>

{#key data.step.note}<NextStep was={data.step.was} waiting={data.step.waiting} spans={plan.next} tasks={plan.tasks.map(({ title }) => title)} onmake={makeTask} onsave={saveStep} />{/key}

{#if work}<Overview tasks={plan.tasks.length} overdue={plan.tasks.filter(({ overdue }) => overdue).length} workshop={work} />{/if}
<Activity of={data.repos} live={data.live} />

{#if changing.length}<ChangeTasks tasks={changing} projects={suggested?.suggest ?? []} saved={notice} onclose={() => (changing = [])} />{/if}
<Notice saved={notice} />

<section class="block" id="tasks">
	<div class="page-head">
		<h2>Tasks <span class="count">{plan.tasks.length}</span></h2>
		<button type="button" class="button" onclick={() => sheet?.open()}>New task</button>
	</div>
	<TaskRows tasks={plan.tasks} projects={false} empty="No open tasks." saved={notice} onchange={(task) => (changing = [task])} />
</section>

{#if plan.inside.length}
	<section class="block">
		<h2>Projects inside <span class="count">{plan.inside.length}</span></h2>
		<ul class="rows" role="list">{#each plan.inside as row (row.href)}<PlanRow of={row} />{/each}</ul>
	</section>
{/if}

{#if data.text}
	{#key data.step.note}<EditText title="Plan" label="Project text" to="/api/projects/text" {...data.text} blocks={plan.blocks} />{/key}
{:else if plan.blocks.length}
	<section class="block" aria-label="Plan">
		<div class="panel"><NoteText of={plan.blocks} sections /></div>
	</section>
{/if}
{#if plan.obsidian}<p class="small"><a href={plan.obsidian}>Edit in Obsidian</a></p>{/if}

{#if work}
	{#if work.findings.length}<Findings of={work.findings} total={work.found ?? 0} />{/if}
	{#if work.tools.length}<Tools of={work.tools} />{/if}
	{#if work.templates.length}<Templates of={work.templates} named={work.repositories.length > 1} />{/if}
	<section class="block" id="repositories">
		<h2>Repositories <span class="count">{work.repositories.length}</span></h2>
		<ul class="rows" role="list">{#each work.repositories as one (one.name)}<RepositoryRow of={one} />{/each}</ul>
	</section>
{/if}

{#if data.part}
	<section class="block">
		<h2>Part of</h2>
		<ul class="rows" role="list"><RepositoryRow of={data.part} live={data.part.live} /></ul>
	</section>
{/if}

{#key plan.name}<RecordForm bind:this={sheet} kind="tasks" one="task" form={data.form} preset={{ project: plan.name }} saved={() => refreshAll()} />{/key}
{#if stored && data.edit}{#key stored.id}<RecordForm bind:this={edit} kind="projects" one="project" form={data.edit} record={stored} hasNote={data.hasNote} {saved} />{/key}{/if}
