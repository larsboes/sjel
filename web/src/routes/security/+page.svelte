<script lang="ts">
	import Decisions from '#lib/ui/Decisions.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Updates from '#lib/ui/Updates.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const security = $derived(data.security);
</script>

<div class="block" data-wide>
	<ToolsHead heading="Security" age={data.age} />
	<div class="row">
		{#if data.headline}<p>{data.headline}</p>{/if}
		{#if data.firstPackage}
			<a class="button" href="/map?view=drawing&at={encodeURIComponent(data.firstPackage)}">
				Explore {counted(data.packageCount, 'package')} with findings
			</a>
		{/if}
	</div>
</div>

{#if security}
	{#if security.gap}<p class="notice" data-wide>{security.gap}</p>{/if}
	<div class="split" data-wide>
		<div class="main">
			<section class="block">
				<h2>Needs you <span class="count">{security.count}</span></h2>
				{#if security.count}
					<Decisions items={security.items} fixes={security.fixes} interactive />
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
		</div>

		<section class="block" id="projects">
			<h2>Projects with updates <span class="count">{security.projects.length}</span></h2>
			{#if security.projects.length}
				<ul class="rows" role="list">
					{#each security.projects as project (project.name)}
						<li>
							<div class="row">
								<h3><a href="/projects/{project.name}">{project.name}</a></h3>
								<span class="facts">
									<a class="small" href={project.mapHref}>Map</a>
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
	</div>
{/if}

<style>
	.split,
	.main {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 2rem;
	}
	@media (width >= 75rem) {
		.split {
			grid-template-columns: minmax(0, 1fr) minmax(20rem, 30rem);
			align-items: start;
			gap: 2rem;
		}
	}
	li {
		display: grid;
		gap: 0.5rem;
	}
</style>
