<script lang="ts">
	import { page } from '$app/state';
	import { technologyList } from '#lib/technologies.js';
	import Beside from '#lib/ui/Beside.svelte';
	import { Beside as Split } from '#lib/ui/beside.svelte.js';
	import Filters from '#lib/ui/Filters.svelte';
	import Severity from '#lib/ui/Severity.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';
	import type { PageData as TechData } from './technology/[name]/$types.js';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const list = $derived(data.technologies && technologyList(data.technologies, search, get('verdict')));
	const split = new Split();
	const techHref = (name: string) => `/tools/technology/${encodeURIComponent(name)}`;
	const openHref = $derived(split.id ? techHref(split.id) : '');
</script>

<div data-wide>
	<ToolsHead age={data.age} />
</div>

{#if list}
	<div data-wide>
		<Filters
			label="Search by name, use or alternative"
			{search}
			name="verdict"
			legend="Verdict"
			options={list.options}
			selected={get('verdict')}
			result="{list.count} of {counted(list.total, 'technology', 'technologies')}"
		/>
	</div>
	<div data-wide>
		<Beside
			href={openHref}
			name={split.id}
			version={data.age.at}
			close={split.close}
		>
			{#snippet children()}
				{#each list.areas as area (area.name)}
					<section class="block">
						<h2>{area.name} <span class="count">{area.technologies.length}</span></h2>
						<ul class="rows" role="list">
							{#each area.technologies as technology (technology.name)}
								<li class={['row opens', { chosen: split.id === technology.name }]}>
									<div>
										<a
											class="name"
											href={techHref(technology.name)}
											onclick={(event) => split.pick(event, technology.name)}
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
			{/snippet}
			{#snippet detail(loaded: TechData)}
				{const t = $derived(loaded.technology)}
				<p>{t.use} <Verdict of={t.verdict} proposed={t.proposed} /></p>
				{#if t.because}<p class="muted small">{t.because}</p>{/if}
				<p class="small">
					<a href="/map?at={encodeURIComponent(`technology:${t.name}`)}">Show on the map</a>{#if t.findings.length} · <a href="/security">Security</a>{/if}
				</p>
				{#if t.projects.length}
					<section class="detail-section">
						<h3>Projects <span class="count">{t.projects.length}</span></h3>
						<ul class="rows" role="list">
							{#each t.projects.slice(0, 6) as project (project.name)}
								<li class="row opens">
									<a class="name" href="/projects/{project.name}">{project.name}</a>
								</li>
							{/each}
						</ul>
					</section>
				{/if}
				{#if t.findings.length}
					<section class="detail-section">
						<h3>Findings <span class="count">{t.findings.length}</span></h3>
						<ul class="rows" role="list">
							{#each t.findings.slice(0, 5) as finding, i (i)}
								<li class="row">
									<span class="small">{finding.package} {finding.version}</span>
									{#if finding.urgent}<span class="tag danger">Urgent</span>{:else}<Severity of={finding.severity} />{/if}
								</li>
							{/each}
						</ul>
					</section>
				{/if}
			{/snippet}
		</Beside>
	</div>
{/if}

<style>
	.urgent {
		color: var(--danger);
		font-weight: 550;
	}
	.detail-section {
		display: grid;
		gap: 0.5rem;
	}
</style>
