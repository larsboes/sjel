<script lang="ts">
	import { clientPage } from '#lib/explore/folders.js';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Lead from '#lib/ui/Lead.svelte';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import Updates from '#lib/ui/Updates.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import Activity from '../Activity.svelte';
	import Findings from '../Findings.svelte';
	import Overview from '../Overview.svelte';
	import PlanRow from '../PlanRow.svelte';
	import Templates from '../Templates.svelte';

	let { data } = $props();
	const { project, projects, tasks, work } = $derived(data);
	const lead = $derived(projects.find(({ next, status }) => next && status === 'active'));
	/** More of them fold. */
	const PROJECTS = 6;
	const TASKS = 10;
</script>

<svelte:head><title>{project.name} · Projects · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/projects">Projects</a>{#if data.client}{' · '}<a href={clientPage(data.client)}>{data.client}</a>{/if}</p>
	<h1>{project.name}</h1>
	{#if data.plan}<p>Part of <a href={data.plan.href}>{data.plan.name}</a></p>{/if}
	{#if data.listed}<p class="small"><a href="/map?at={encodeURIComponent(`project:${project.name}`)}">Show on the map</a></p>{/if}
	<DataAge of={data.age} />
	<OntologyTrail context={data.ontology} mode="crumbs" />
</div>

{#if lead}<Lead href={lead.href} picture={lead.picture} above="Next in {lead.name}" title={lead.next} />{/if}
<Overview tasks={tasks.length} overdue={tasks.filter(({ overdue }) => overdue).length} workshop={work} at="updates" />
<Activity of={data.repos} live={data.live} />

{#if projects.length}
	<section class="block">
		<h2>Projects <span class="count">{projects.length}</span></h2>
		<ul class="rows" role="list">{#each projects.slice(0, PROJECTS) as one (one.href)}<PlanRow of={one} led={one === lead} />{/each}</ul>
		{#if projects.length > PROJECTS}
			<details>
				<summary>Show {projects.length - PROJECTS} more</summary>
				<ul class="rows" role="list">{#each projects.slice(PROJECTS) as one (one.href)}<PlanRow of={one} />{/each}</ul>
			</details>
		{/if}
	</section>
{/if}
{#if tasks.length}
	<section class="block" id="tasks">
		<h2>Tasks <span class="count">{tasks.length}</span></h2>
		<TaskRows tasks={tasks.slice(0, TASKS)} rest={tasks.slice(TASKS)} empty="" />
	</section>
{/if}
{#if work.findings.length}<Findings of={work.findings} total={work.found ?? 0} />{/if}

{#if project.updates}
	<section class="block" id="updates">
		<h2>Updates <span class="count">{project.updates.updates.length}</span></h2>
		<div class="rows"><div><Updates of={project.updates.updates} /></div></div>
	</section>
{/if}

{#if project.technologies.length}
	<section class="block">
		<h2>Technologies <span class="count">{project.technologies.length}</span></h2>
		<ul class="rows" role="list">
			{#each project.technologies as technology (technology.name)}
				<li class="row opens">
					<div>
						<a class="name" href="/tools/technology/{encodeURIComponent(technology.name)}"
							>{technology.name}</a
						>
						<p class="muted small">{technology.use}</p>
					</div>
					<span class="facts">{#if technology.version}<span>{technology.version}</span>{/if}<Verdict
							of={technology.verdict}
						/></span>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if work.templates.length}<Templates of={work.templates} named={false} />{/if}

{#if project.packages.length}
	<section class="block">
		<h2>Packages <span class="count">{project.packages.length}</span></h2>
		<ul class="rows" role="list">
			{#each project.packages as item (item.id)}
				<li class="row">
					<span>{item.name}</span>
					<span class="facts"><span>{item.version}</span><span>{item.kind}</span></span>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if data.listed}<OntologyTrail context={data.ontology} />{/if}

<style>
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
</style>
