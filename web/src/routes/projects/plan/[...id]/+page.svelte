<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import NoteText from '#lib/note/NoteText.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';
	import PlanRow from '../../PlanRow.svelte';
	import ProjectText from './ProjectText.svelte';
	import NextStep from './NextStep.svelte';

	let { data } = $props();
	const plan = $derived(data.plan);
	let sheet = $state<ReturnType<typeof RecordForm>>();
</script>

<svelte:head><title>{plan.name} · Projects · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/projects">Projects</a></p>
	<h1>{plan.name}</h1>
	{#if plan.summary}<p>{plan.summary}</p>{/if}
	{#if plan.status !== 'active'}<p><span class="tag">{plan.status}</span></p>{/if}
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
</div>

{#key data.step.note}<NextStep {...data.step} spans={plan.next} />{/key}

<section class="block">
	<div class="page-head">
		<h2>Tasks <span class="count">{plan.tasks.length}</span></h2>
		<button type="button" class="button" onclick={() => sheet?.open()}>New task</button>
	</div>
	<TaskRows tasks={plan.tasks} projects={false} empty="No open tasks." />
</section>

{#if plan.inside.length}
	<section class="block">
		<h2>Projects inside <span class="count">{plan.inside.length}</span></h2>
		<ul class="rows" role="list">{#each plan.inside as row (row.href)}<PlanRow of={row} />{/each}</ul>
	</section>
{/if}

{#if data.text}
	{#key data.step.note}<ProjectText {...data.text} blocks={plan.blocks} />{/key}
{:else if plan.blocks.length}
	<section class="block" aria-label="Plan">
		<div class="panel"><NoteText of={plan.blocks} sections /></div>
	</section>
{/if}
{#if plan.obsidian}<p class="small"><a href={plan.obsidian}>Edit in Obsidian</a></p>{/if}

{#key plan.name}<RecordForm bind:this={sheet} kind="tasks" one="task" form={data.form} preset={{ project: plan.name }} saved={() => refreshAll()} />{/key}
