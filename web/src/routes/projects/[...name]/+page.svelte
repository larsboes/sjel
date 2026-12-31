<script lang="ts">
	import { clientPage } from '#lib/explore/folders.js';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Updates from '#lib/ui/Updates.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const project = $derived(data.project);
</script>

<svelte:head><title>{project.name} · Projects · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/projects">Projects</a>{#if data.client}{' · '}<a href={clientPage(data.client)}>{data.client}</a>{/if}</p>
	<h1>{project.name}</h1>
	{#if project.findings !== null}
		<p>{counted(project.findings, 'open finding')} in the last scan.</p>
	{/if}
	{#if data.plan}<p>Part of <a href={data.plan.href}>{data.plan.name}</a></p>{/if}
	<p class="small"><a href="/map?at={encodeURIComponent(`project:${project.name}`)}">Show on the map</a></p>
	<DataAge of={data.age} />
</div>

{#if project.updates}
	<section class="block">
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
