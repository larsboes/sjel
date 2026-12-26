<script lang="ts">
	import Filters from '#lib/ui/Filters.svelte';
	import More from '#lib/ui/More.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { list, filters } = $derived(data);

	/** The one version, or how many places use the package. */
	function usage(uses: { by: string; version: string }[]): string {
		const places = [...new Set(uses.map((u) => u.by))];
		return places.length === 1 ? places[0]! : `${places.length} places`;
	}
	const versions = (uses: { version: string }[]) =>
		[...new Set(uses.map((u) => u.version).filter(Boolean))].join(', ');
</script>

<ToolsHead age={data.age} />

{#if list}
	<Filters
		remote
		label="Search by name or description"
		search={data.search}
		name="state"
		legend="Packages"
		options={list.options}
		selected={filters.state}
		result="{list.count} of {counted(list.total, 'package')}"
	>
		{#snippet more()}
			<select name="kind" aria-label="Kind" value={filters.kind}>
				<option value="">All kinds</option>
				{#each list.kinds as kind (kind.value)}
					<option value={kind.value}>{kind.label} ({kind.count})</option>
				{/each}
			</select>
			<select name="project" aria-label="Used by" value={filters.project}>
				<option value="">Used anywhere</option>
				{#each list.projects as project (project)}<option value={project}>{project}</option>{/each}
			</select>
		{/snippet}
	</Filters>
	{#if list.count}
		<ul class="rows" role="list">
			{#each list.rows as item (item.id)}
				<li>
					<div class="row">
						{#if item.repository}
							<a class="name" href="https://github.com/{item.repository}" rel="noreferrer">{item.name}</a>
						{:else}
							<span class="name">{item.name}</span>
						{/if}
						<span class="facts">
							{#if item.urgent}
								<span class="tag danger">{item.urgent} urgent</span>
							{:else if item.findings}
								<span>{counted(item.findings, 'finding')}</span>
							{/if}
							<span>{item.kind}</span>
							<Verdict of={item.verdict} />
						</span>
					</div>
					{#if item.description}<p class="muted small">{item.description}</p>{/if}
					<p class="small">
						{usage(item.uses)}{versions(item.uses) && ` · ${versions(item.uses)}`}
					</p>
				</li>
			{/each}
		</ul>
		<More shown={list.rows.length} count={list.count} />
	{:else}
		<p class="empty">No package matches. <a href="/tools/packages">Clear the filters</a></p>
	{/if}
{/if}
