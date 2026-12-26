<script lang="ts">
	import { page } from '$app/state';
	import { technologyList } from '#lib/technologies.js';
	import Filters from '#lib/ui/Filters.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const list = $derived(data.technologies && technologyList(data.technologies, search, get('verdict')));
</script>

<ToolsHead age={data.age} />

{#if list}
	<Filters
		label="Search by name, use or alternative"
		{search}
		name="verdict"
		legend="Verdict"
		options={list.options}
		selected={get('verdict')}
		result="{list.count} of {counted(list.total, 'technology', 'technologies')}"
	/>
	{#each list.areas as area (area.name)}
		<section class="block">
			<h2>{area.name} <span class="count">{area.technologies.length}</span></h2>
			<ul class="rows" role="list">
				{#each area.technologies as technology (technology.name)}
					<li class="row opens">
						<div>
							<a class="name" href="/tools/technology/{encodeURIComponent(technology.name)}"
								>{technology.name}</a
							>
							<p class="muted small">{technology.use}</p>
						</div>
						<span class="facts">
							{#if technology.findings}
								<span class={{ urgent: technology.urgent }}
									>{counted(technology.findings, 'finding')}{technology.urgent ? ', urgent' : ''}</span
								>
							{/if}
							{#if technology.projects}<span>{counted(technology.projects, 'project')}</span>{/if}
							<Verdict of={technology.verdict} proposed={technology.proposed} />
						</span>
					</li>
				{/each}
			</ul>
		</section>
	{:else}
		<p class="empty">No technology matches. <a href="/tools">Clear the filters</a></p>
	{/each}
{/if}

<style>
	.urgent {
		color: var(--danger);
		font-weight: 550;
	}
</style>
