<script lang="ts">
	import DataAge from '#lib/ui/DataAge.svelte';
	import Decisions from '#lib/ui/Decisions.svelte';
	import Updates from '#lib/ui/Updates.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const security = $derived(data.security);
</script>

<svelte:head><title>Security · Sjel</title></svelte:head>

<div class="block">
	<h1>Security</h1>
	{#if data.headline}<p>{data.headline}</p>{/if}
	<DataAge of={data.age} />
</div>

{#if security}
	{#if security.gap}<p class="notice">{security.gap}</p>{/if}
	<section class="block">
		<h2>Needs you <span class="count">{security.count}</span></h2>
		{#if security.count}
			<Decisions items={security.items} fixes={security.fixes} />
		{:else}
			<p class="empty">The last scan has no open decision.</p>
		{/if}
	</section>

	{#if security.waiting.length}
		<section class="block">
			<h2>Waits for upstream <span class="count">{security.waiting.length}</span></h2>
			<Decisions items={[]} fixes={security.waiting} />
		</section>
	{/if}

	<section class="block" id="projects">
		<h2>Projects with updates <span class="count">{security.projects.length}</span></h2>
		{#if security.projects.length}
			<ul class="rows" role="list">
				{#each security.projects as project (project.name)}
					<li>
						<div class="row">
							<h3><a href="/projects/{project.name}">{project.name}</a></h3>
							<span class="facts">
								<span>{counted(project.updates.length, 'update')}</span>
								<span>Policy: {project.policy}</span>
							</span>
						</div>
						<Updates of={project.updates} />
					</li>
				{/each}
			</ul>
		{:else}
			<p class="empty">No project has a security update.</p>
		{/if}
	</section>
{/if}

<style>
	li {
		display: grid;
		gap: 0.5rem;
	}
</style>
