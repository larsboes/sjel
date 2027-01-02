<script lang="ts">
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import type { SharedTool } from '#lib/server/projects/workshop.js';
	import DataAges from '#lib/ui/DataAges.svelte';
	import Lead from '#lib/ui/Lead.svelte';
	import { counted, someOf } from '#lib/ui/text.js';
	import Verdict from '#lib/ui/Verdict.svelte';
	import Findings from '../../Findings.svelte';
	import LiveAge from '../../LiveAge.svelte';
	import Overview from '../../Overview.svelte';
	import PlanRow from '../../PlanRow.svelte';
	import RepositoryRow from '../../RepositoryRow.svelte';
	import Templates from '../../Templates.svelte';

	let { data } = $props();
	const { work } = $derived(data);
	const lead = $derived(data.projects.find(({ next, status }) => next && status === 'active'));
	/** More tasks and tools than this fold. */
	const TASKS = 10;
	const TOOLS = 8;
</script>

<svelte:head><title>{data.name} · Clients · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/projects">Projects</a> · Client</p>
	<h1>{data.name}</h1>
	<DataAges of={[...(data.notes ? [data.notes] : []), ...work.ages]} />
	{#if Object.keys(data.glances).length}<LiveAge of={data.live} />{/if}
</div>

{#if lead}<Lead href={lead.href} picture={lead.picture} above="Next in {lead.name}" title={lead.next} />{/if}
<Overview tasks={data.tasks.length} overdue={data.tasks.filter(({ overdue }) => overdue).length} workshop={work} />

<section class="block" id="repositories">
	<h2>Projects <span class="count">{data.projects.length + data.alone.length}</span></h2>
	<ul class="rows" role="list">
		{#each data.projects as project (project.href)}<PlanRow of={project} led={project === lead} live={data.glances[project.href]} />{/each}
		{#each data.alone as repository (repository.name)}<RepositoryRow of={repository} live={data.glances[repository.name]} />{/each}
	</ul>
</section>

{#if data.tasks.length}
	<section class="block" id="tasks">
		<h2>Tasks <span class="count">{data.tasks.length}</span></h2>
		<TaskRows tasks={data.tasks.slice(0, TASKS)} rest={data.tasks.slice(TASKS)} empty="" />
	</section>
{/if}

{#if work.findings.length}<Findings of={work.findings} total={work.found ?? 0} />{/if}

{#snippet tools(list: SharedTool[])}
	<ul class="rows" role="list">
		{#each list as tool (tool.href)}
			<li class="row opens">
				<div>
					<a class="name" href={tool.href}>{tool.name}</a>
					{#if tool.others.length}<p class="muted small">Also in {someOf(tool.others)}</p>{/if}
				</div>
				<span class="facts">{#if tool.here > 1}<span>{counted(tool.here, 'project')} here</span>{/if}<Verdict of={tool.verdict} /></span>
			</li>
		{/each}
	</ul>
{/snippet}

{#if work.shared.length}
	<section class="block">
		<h2>Tools in several projects here <span class="count">{work.shared.length}</span></h2>
		{@render tools(work.shared.slice(0, TOOLS))}
		{#if work.shared.length > TOOLS}
			<details>
				<summary>Show {work.shared.length - TOOLS} more</summary>
				{@render tools(work.shared.slice(TOOLS))}
			</details>
		{/if}
	</section>
{/if}
{#if work.elsewhere.length}
	<section class="block">
		<h2>Tools shared with other projects <span class="count">{work.elsewhere.length}</span></h2>
		{@render tools(work.elsewhere.slice(0, TOOLS))}
		{#if work.elsewhere.length > TOOLS}
			<details>
				<summary>Show {work.elsewhere.length - TOOLS} more</summary>
				{@render tools(work.elsewhere.slice(TOOLS))}
			</details>
		{/if}
	</section>
{/if}

{#if work.templates.length}<Templates of={work.templates} named />{/if}

<style>
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
	.row {
		overflow-wrap: anywhere;
	}
</style>
