<script lang="ts">
	import Filters from '#lib/ui/Filters.svelte';
	import More from '#lib/ui/More.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { counted, someOf } from '#lib/ui/text.js';

	let { data } = $props();
</script>

<ToolsHead age={data.age} />

{#if data.list}
	<Filters
		remote
		label="Search by name, topic or language"
		search={data.search}
		name="filter"
		legend="Repositories"
		options={data.list.options}
		selected={data.filter}
		result="{data.list.count} of {counted(data.list.total, 'repository', 'repositories')}"
	/>
	{#if data.list.count}
		<ul class="rows" role="list">
			{#each data.list.rows as repository (repository.name)}
				<li>
					<div class="row">
						<a class="name" href="https://github.com/{repository.name}" rel="noreferrer"
							>{repository.name}</a
						>
						<span class="facts">
							{#if repository.archived}<span>Archived</span>{/if}
							{#if repository.private}<span>Private</span>{/if}
							{#if repository.language}<span>{repository.language}</span>{/if}
							{#if repository.stars}<span>{counted(repository.stars, 'star')}</span>{/if}
							{#if repository.radar}<span>Radar: {repository.radar}</span>{/if}
							<Verdict of={repository.verdict} />
						</span>
					</div>
					{#if repository.description}<p class="muted small">{repository.description}</p>{/if}
					{#if repository.usedBy.length}
						<p class="small">Used by {someOf(repository.usedBy)}</p>
					{/if}
				</li>
			{/each}
		</ul>
		<More shown={data.list.rows.length} count={data.list.count} />
	{:else}
		<p class="empty">
			No repository matches. <a href="/tools/repositories">Clear the filters</a>
		</p>
	{/if}
{/if}
