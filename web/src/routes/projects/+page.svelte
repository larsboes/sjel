<script lang="ts">
	import { untrack } from 'svelte';
	import { goto, refreshAll } from '$app/navigation';
	import { page } from '$app/state';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import SortSheet, { type SortMove } from '#lib/records/SortSheet.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import { clientPage } from '#lib/explore/folders.js';
	import { projectList } from '#lib/projects.js';
	import { clock } from '#lib/projects/clock.js';
	import { factsOf } from '#lib/projects/live.js';
	import Facts from './Facts.svelte';
	import LiveAge from './LiveAge.svelte';
	import Mark from './Mark.svelte';
	import Now from './Now.svelte';
	import PlanRow from './PlanRow.svelte';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';
	import DataAges from '#lib/ui/DataAges.svelte';
	import Filters from '#lib/ui/Filters.svelte';
	import Lead from '#lib/ui/Lead.svelte';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const { search, get } = $derived(listQuery(page.url));
	const list = $derived(projectList(data.projects, search, get('filter')));
	const stack = $derived(data.data[0]!);
	const problems = $derived(data.data.slice(1).filter((source) => source.state !== 'ok'));
	/** The repositories open by themselves for a search in them, and when there is nothing else to show. */
	const wanted = $derived(Boolean(search || get('filter')) || !data.plans.length);
	let open = $state(untrack(() => wanted));
	$effect(() => {
		if (wanted) open = true;
	});
	/** What is next comes first. The order of the owner stays inside both halves. */
	const plans = $derived(data.plans.map((group) => ({ ...group, active: group.active.toSorted((a, b) => Number(!a.next) - Number(!b.next)) })));
	/** A long group shows its most important projects. One hidden row would only swap a project for a button. */
	const SHOWN = 6;
	const cut = (rows: unknown[]) => (rows.length > SHOWN + 1 ? SHOWN : rows.length);
	/** The first step of the most important group. */
	const lead = $derived(plans.flatMap(({ main, active }) => [...(main?.status === 'active' ? [main] : []), ...active]).find(({ next }) => next));
	let sheet = $state<ReturnType<typeof RecordForm>>();
	const deleted = $derived(page.state.deleted);
	let message = $derived(deleted ? `Deleted “${deleted.name}”.` : '');
	let batch = $derived(deleted?.batch ?? '');
	let sorting = $state(false);
	/** Each answer also says that the project was looked at, so the next round asks only for the others. */
	const answers: SortMove[] = [
		...['1', '2', '3'].map((priority) => ({ label: `Priority ${priority}`, values: () => ({ priority }) })),
		...Object.entries({ Waiting: 'waiting', Later: 'later', Done: 'done', Drop: 'dropped' }).map(([label, status]) => ({ label, values: () => ({ status }) })),
		{ label: 'Keep' }
	].map((one) => ({ ...one, seen: true }));
	async function sorted(changed: boolean) {
		if (changed) await refreshAll();
		sorting = false;
	}
	const updates = $derived(data.projects.reduce((n, p) => n + p.updates, 0));
</script>

<svelte:head><title>Projects · Sjel</title></svelte:head>

<div data-full>
	<div class="page-head">
		<h1>Projects</h1>
		<div class="actions">
			{#if data.sort.length > 1}<button type="button" class="button" onclick={() => (sorting = true)}>Sort</button>{/if}
			<button type="button" class="button primary icon" aria-label="New project" onclick={() => sheet?.open()}><Icon name="plus" /></button>
		</div>
	</div>
	<Undo bind:message bind:batch />
</div>

{#if data.notes.state !== 'ok'}<DataAge of={data.notes} />{/if}
<LiveAge of={data.live} />
<Now of={data.now} />

{#if lead}
	<div data-full><Lead href={lead.href} picture={data.pictures[lead.href] ?? ''} above="Next in {lead.name}" title={lead.next} /></div>
{/if}
{#if data.clients.length}
	<nav class="clients" aria-labelledby="clients" data-full>
		<h2 id="clients">Clients</h2>
		<ul role="list">{#each data.clients as client (client)}<li><a class="button" href={clientPage(client)}>{client}</a></li>{/each}</ul>
	</nav>
{/if}
{#if plans.length}
	<div class="plans" data-full>
		{#each plans as group (group.name)}
			<ul class="rows" role="list">
				{#if group.main}<PlanRow of={group.main} main picture={data.pictures[group.main.href]} live={data.glances[group.main.href]} led={group.main === lead} />{:else}<li class="head"><Mark name={group.name} picture="" /><h2>{group.name}</h2></li>{/if}
				{#each group.active.slice(0, cut(group.active)) as row (row.href)}<PlanRow of={row} picture={data.pictures[row.href]} live={data.glances[row.href]} led={row === lead} />{/each}
				{#if group.active.length > cut(group.active)}
					<li>
						<details>
							<summary class="muted">{group.active.length - cut(group.active)} more</summary>
							<ul class="rows later" role="list">{#each group.active.slice(cut(group.active)) as row (row.href)}<PlanRow of={row} picture={data.pictures[row.href]} live={data.glances[row.href]} />{/each}</ul>
						</details>
					</li>
				{/if}
				{#if group.later.length}
					<li>
						<details>
							<summary class="muted">Later <span class="number">{group.later.length}</span></summary>
							<ul class="rows later" role="list">{#each group.later as row (row.href)}<PlanRow of={row} live={data.glances[row.href]} />{/each}</ul>
						</details>
					</li>
				{/if}
			</ul>
		{/each}
	</div>
{/if}

{#if data.closed.length}
	<details data-full>
		<summary><h2>Closed <span class="count">{data.closed.length}</span></h2></summary>
		<ul class="rows" role="list">{#each data.closed as { name, href, status } (href)}<li class="row opens"><a class="name" {href}>{name}</a><span class="facts"><span class="tag">{status}</span></span></li>{/each}</ul>
	</details>
{/if}

<details bind:open data-full>
	<summary><h2>Repositories <span class="count">{data.projects.length}</span></h2>{#if updates}<span class="updates small">{counted(updates, 'update')}</span>{/if}</summary>
	<div class="repositories">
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
						{const live = $derived(data.glances[`/projects/${project.name}`])}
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
							{#if live}<Facts of={factsOf(live, clock.now)} />{/if}
						</li>
					{/each}
				</ul>
			</section>
		{:else}
			<p class="empty">
				{#if list.total}No project matches. <a href="/projects">Clear the filters</a>{:else}No project is in the hourly snapshots.{/if}
			</p>
		{/each}
	</div>
</details>

{#if sorting}<SortSheet title="Projects" kind="projects" cards={data.sort} {answers} onclose={sorted} />{/if}
<RecordForm bind:this={sheet} kind="projects" one="project" form={data.form} saved={({ id }) => goto(`/projects/plan/${id}`)} />

<style>
	/* The groups fill the columns from the top, so a short one leaves no hole. */
	.plans {
		columns: 24rem;
		column-gap: 1rem;
	}
	.plans > ul {
		margin-bottom: 1rem;
		break-inside: avoid;
	}
	.clients,
	.clients ul {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}
	.clients ul {
		min-width: 0;
	}
	.clients h2 {
		margin-right: 0.25rem;
	}
	.head {
		display: flex;
		align-items: center;
		gap: 0.875rem;
	}
	summary {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		min-height: var(--target);
	}
	/* The row around it has the space already. */
	li summary {
		margin-block: -0.5rem;
	}
	.later {
		margin: 0.5rem calc(-1 * var(--inset)) -0.8125rem;
		background: none;
		box-shadow: none;
	}
	.repositories {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.5rem;
		padding-top: 0.75rem;
	}
	summary .updates {
		margin-left: 0.5rem;
	}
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
