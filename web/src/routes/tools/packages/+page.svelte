<script lang="ts">
	import Filters from '#lib/ui/Filters.svelte';
	import More from '#lib/ui/More.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { counted, someOf } from '#lib/ui/text.js';

	let { data } = $props();
	const { list, filters } = $derived(data);

	/** Unique places that use the package. */
	const placesOf = (uses: { by: string; version: string }[]) => [...new Set(uses.map((u) => u.by))];
	const placeHref = (place: string) =>
		place === 'This Mac' ? `/map?at=${encodeURIComponent(`mac:${place}`)}` : `/projects/${place}`;
	const versions = (uses: { version: string }[]) =>
		[...new Set(uses.map((u) => u.version).filter(Boolean))].join(', ');
</script>

<div data-wide>
	<ToolsHead age={data.age} />
</div>

{#if list}
	<div data-wide>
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
	</div>
	{#if list.count}
		<ul class="rows" role="list" data-wide>
			{#each list.rows as item (item.id)}
				{const places = $derived(placesOf(item.uses))}
				<li>
					<div class="row">
						{#if item.repository}
							<a class="name" href="https://github.com/{item.repository}" rel="noreferrer">{item.name}</a>
						{:else}
							<span class="name">{item.name}</span>
						{/if}
						<span class="facts">
							{#if item.urgent}
								<a class="tag danger" href="/security">{item.urgent} urgent</a>
							{:else if item.findings}
								<a href="/security">{counted(item.findings, 'finding')}</a>
							{/if}
							{#if item.technology}
								<a href="/tools/technology/{encodeURIComponent(item.technology)}">{item.technology}</a>
							{/if}
							<a href="/map?at={encodeURIComponent(`package:${item.id}`)}">Map</a>
							<span>{item.kind}</span>
							<Verdict of={item.verdict} />
						</span>
					</div>
					{#if item.description}<p class="muted small">{item.description}</p>{/if}
					<p class="small">
						{#if places.length === 1}
							<a href={placeHref(places[0]!)}>{places[0]}</a>
						{:else}
							{places.length} places ({someOf(places)})
						{/if}{versions(item.uses) && ` · ${versions(item.uses)}`}
					</p>
				</li>
			{/each}
		</ul>
		<More shown={list.rows.length} count={list.count} />
	{:else}
		<p class="empty">No package matches. <a href="/tools/packages">Clear the filters</a></p>
	{/if}
{/if}
