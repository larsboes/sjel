<script lang="ts">
	import Filters from '#lib/ui/Filters.svelte';
	import More from '#lib/ui/More.svelte';
	import Places from '#lib/ui/Places.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { versionGroups } from '#lib/package-versions.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { list, filters } = $derived(data);

	/** Unique places that use the package. */
	const placesOf = (uses: { by: string; version: string }[]) => [...new Set(uses.map((u) => u.by))];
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
				{const versions = $derived(versionGroups(item.uses))}
				{const map = $derived(`/map?view=drawing&at=${encodeURIComponent(`package:${item.id}`)}`)}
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
							<a href={map}>Map</a>
							<span>{item.kind}</span>
							<Verdict of={item.verdict} />
						</span>
					</div>
					{#if item.description}<p class="muted small">{item.description}</p>{/if}
					{#if places.length > 1 || versions.length > 1}
						<details class="small">
							<summary>{counted(places.length, 'place')} · {counted(versions.filter((v) => v.version).length, 'known version')}</summary>
							{#each versions as group (group.version)}
								<div class="release">
									{#if group.version}
										<a class="number" href="{map}&version={encodeURIComponent(group.version)}">{group.version}</a>
									{:else}<span class="muted">Version unknown</span>{/if}
									<span><Places places={group.places} pages={data.pages} limit={group.places.length} /></span>
								</div>
							{/each}
						</details>
					{:else if places.length}
						<p class="small"><Places {places} pages={data.pages} /> · {versions[0]?.version || 'Version unknown'}</p>
					{:else}
						<p class="small muted">No recorded use</p>
					{/if}
				</li>
			{/each}
		</ul>
		<More shown={list.rows.length} count={list.count} />
	{:else}
		<p class="empty">No package matches. <a href="/tools/packages">Clear the filters</a></p>
	{/if}
{/if}

<style>
	details {
		margin-top: 0.375rem;
	}
	summary {
		color: var(--accent);
		padding-block: 0.5rem;
	}
	.release {
		display: grid;
		grid-template-columns: minmax(0, 1fr) minmax(0, 2fr);
		gap: 0.75rem;
		padding-block: 0.625rem;
		border-top: 1px solid var(--line);
		overflow-wrap: anywhere;
	}
</style>
