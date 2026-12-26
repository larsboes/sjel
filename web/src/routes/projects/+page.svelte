<script lang="ts">
	import { page } from '$app/state';
	import { projectList } from '#lib/projects.js';
	import QueueLine from '#lib/ui/QueueLine.svelte';
	import DataAges from '#lib/ui/DataAges.svelte';
	import Filters from '#lib/ui/Filters.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const list = $derived(projectList(data.projects, search, get('filter')));
	const stack = $derived(data.data[0]!);
	const problems = $derived(data.data.slice(1).filter((source) => source.state !== 'ok'));
</script>

<svelte:head><title>Projects · Sjel</title></svelte:head>

<h1 data-full>Projects</h1>
<QueueLine />

<div class="block">
	<h2>Hourly snapshots</h2>
	<p><a class="link" href="/map">See on the map how they connect</a></p>
	<DataAges of={[stack, ...problems]} />
</div>

{#if list.total}
	<Filters
		label="Search by name"
		{search}
		name="filter"
		legend="Filter"
		options={list.options}
		selected={get('filter')}
		result="{list.count} of {counted(list.total, 'project')}"
	/>
{/if}

{#each list.groups as group (group.name)}
	<section class="block">
		<h2>{group.name || 'Other'} <span class="count">{group.projects.length}</span></h2>
		<ul class="rows columns" role="list">
			{#each group.projects as project (project.name)}
				<li class="row opens">
					<a class="name" href="/projects/{project.name}"
						>{group.name ? project.name.slice(group.name.length + 1) : project.name}</a
					>
					<span class="facts">
						{#if project.updates}<span class="updates">{counted(project.updates, 'update')}</span>{/if}
						{#if project.findings}<span>{counted(project.findings, 'finding')}</span>{/if}
						{#if project.technologies}
							<span>{counted(project.technologies, 'technology', 'technologies')}</span>
						{/if}
						{#if project.packages}<span>{counted(project.packages, 'package')}</span>{/if}
					</span>
				</li>
			{/each}
		</ul>
	</section>
{:else}
	<p class="empty">
		{#if list.total}No project matches. <a href="/projects">Clear the filters</a>{:else}No project is in the hourly snapshots.{/if}
	</p>
{/each}

<style>
	/* Room for a finger that does not move the lines. */
	.link,
	.empty a {
		padding-block: 0.875rem;
	}
	.updates {
		color: var(--warn);
		font-weight: 550;
	}
</style>
