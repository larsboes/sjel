<script lang="ts">
	import { untrack } from 'svelte';
	import { SvelteSet } from 'svelte/reactivity';
	import { refreshAll, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import SortSheet, { type SortCard } from '#lib/records/SortSheet.svelte';
	import ChangeTasks from '#lib/tasks/ChangeTasks.svelte';
	import { DAYS, MOVES } from '#lib/tasks/moves.js';
	import { similarTo } from '#lib/tasks/similar.js';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import type { TaskRow } from '#lib/server/overview/tasks.js';
	import { addDays } from '#lib/trips/time.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Filters from '#lib/ui/Filters.svelte';
	import { matcher } from '#lib/ui/filter.js';
	import { listQuery } from '#lib/ui/query.js';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const saved = new Saved();
	const { search, get } = $derived(listQuery(page.url));
	const project = $derived(get('project'));
	const all = $derived(data.groups.flatMap(({ tasks }) => tasks));
	const projects = $derived([...new Set([...all.map((t) => t.project), project])].filter(Boolean).sort((a, b) => a.localeCompare(b, 'en')));
	const suggested = $derived(data.form.find(({ name }) => name === 'project') as { suggest?: string[] } | undefined);
	const goalOf = (record: TaskRow['record']) => (record ? data.goals[record.id] : undefined);
	const found = $derived.by(() => {
		const matches = matcher(search);
		const keep = ({ title, project: of, record }: TaskRow) => (!project || of === project) && matches(title, of, goalOf(record)?.name ?? '');
		return data.groups.map(({ name, tasks }) => ({ name, tasks: tasks.filter(keep) })).filter(({ tasks }) => tasks.length);
	});
	const shown = $derived(found.flatMap(({ tasks }) => tasks));
	const later = $derived(found.find(({ name }) => name === 'Later')?.tasks ?? []);
	/** The projects of **Later** open one at a time. A search and a filter show their few tasks at once. */
	const folded = $derived.by(() => {
		if (search || project) return [];
		const groups = [...Map.groupBy(later, (task) => task.project)].sort(([a], [b]) => Number(!a) - Number(!b) || a.localeCompare(b, 'en'));
		return groups.length > 1 ? groups : [];
	});

	/** What a new task may repeat: everything open and the ideas. */
	const known = $derived([...all.map(({ href, title }) => ({ id: href, name: title, href })), ...data.ideas.map(({ href, title }) => ({ id: href, name: title, href }))]);

	let sheet = $state<ReturnType<typeof RecordForm>>();
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			sheet?.open();
			replaceState('', {});
		});
	});
	const deleted = page.state.deleted;
	if (deleted) [saved.message, saved.batch] = [`Deleted “${deleted.name}”.`, deleted.batch];

	/** The list stays, so the next one can follow at once. */
	async function added({ name, batch }: { name: string; batch: string }) {
		[saved.message, saved.batch] = [`Added “${name}”.`, batch];
		await refreshAll();
	}
	/** An idea becomes a task and keeps its ID, so its links stay. */
	const start = (idea: (typeof data.ideas)[number]) => saved.change('tasks', [{ id: idea.id, revision: idea.revision, values: { status: 'open' } }], `“${idea.title}” is a task now.`);

	const chosen = new SvelteSet<string>();
	let choosing = $state(false);
	/** Only what the owner still sees, also after a search. */
	const picked = $derived(shown.filter(({ record }) => record && chosen.has(record.id)));
	let changing = $state.raw<TaskRow[]>([]);
	function stop() {
		choosing = false;
		chosen.clear();
	}
	function changed(done: boolean) {
		changing = [];
		if (done) stop();
	}
	const own = (tasks: TaskRow[]) => tasks.flatMap(({ record }) => (record ? [record.id] : []));
	function chooseAll(tasks: TaskRow[], on: boolean) {
		for (const id of own(tasks)) if (on) chosen.add(id); else chosen.delete(id);
	}

	/** A day is a decision already, so only the tasks without one wait for an answer. */
	const unsorted = $derived(later.filter(({ record, day }) => record && !day));
	let sorting = $state(false);
	const card = (task: TaskRow): SortCard => ({
		...task.record!, title: task.title, href: task.href, day: task.day, doing: task.doing,
		facts: [task.project, goalOf(task.record)?.name ?? ''].filter(Boolean), text: data.words[task.record!.id] ?? '', similar: data.similar[task.record!.id]
	});
	const answers = [
		MOVES.now, MOVES.next, { label: MOVES.later.label }, MOVES.done, MOVES.idea, MOVES.cancel,
		...DAYS.map(({ label, days }) => ({ label, values: (_: SortCard, today: string) => ({ due: addDays(today, days) }) }))
	];
	async function sorted(done: boolean) {
		if (done) await refreshAll();
		sorting = false;
	}
</script>

<svelte:head><title>Tasks · Sjel</title></svelte:head>

<div class="block">
	<div class="page-head">
		<h1>Tasks</h1>
		<div class="actions">
			{#if all.length && !choosing}<button type="button" class="button" onclick={() => (choosing = true)}>Select</button>{/if}
			<button type="button" class="button primary icon" aria-label="New task" onclick={() => sheet?.open()}><Icon name="plus" /></button>
		</div>
	</div>
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
</div>

{#if all.length}
	<Filters label="Search tasks" {search} name="filter" legend="Filter" options={[]} selected="" tight narrowed={!!(search || project)} result="{shown.length} of {counted(all.length, 'task')}">
		{#snippet more()}
			<select name="project" aria-label="Project" value={project}>
				<option value="">All projects</option>
				{#each projects as name (name)}<option value={name}>{name}</option>{/each}
			</select>
		{/snippet}
	</Filters>
{/if}

{#snippet rows(tasks: TaskRow[], projects = true)}
	<TaskRows {tasks} {projects} goals={data.goals} {saved} onchange={(task) => (changing = [task])} chosen={choosing ? chosen : undefined} />
{/snippet}

{#each found as { name, tasks } (name)}
	<section class="block" aria-label={name}>
		<div class="page-head">
			<h2>{name} <span class="count">{tasks.length}</span></h2>
			{#if name === 'Later' && unsorted.length > 1 && !choosing}<button type="button" class="button" onclick={() => (sorting = true)}>Sort</button>{/if}
		</div>
		{#if name === 'Later' && folded.length}
			<div class="rows">
				{#each folded as [of, tasks] (of)}
					<details name="later">
						<summary><span class="name">{of || 'No project'}</span> <span class="muted number">{tasks.length}</span></summary>
						{#if choosing && own(tasks).length}
							{const on = $derived(own(tasks).every((id) => chosen.has(id)))}
							<p><button type="button" class="button quiet" onclick={() => chooseAll(tasks, !on)}>{on ? 'None of them' : 'All of them'}</button></p>
						{/if}
						{@render rows(tasks, false)}
					</details>
				{/each}
			</div>
		{:else}{@render rows(tasks, !project)}{/if}
	</section>
{:else}
	<p class="muted">{all.length ? 'Nothing matches.' : 'No open tasks.'}</p>
{/each}

{#if data.ideas.length}
	<details>
		<summary>Ideas <span class="count">{data.ideas.length}</span></summary>
		<ul class="rows" role="list">
			{#each data.ideas as idea (idea.id)}
				<li class="row tight opens">
					<a class="name" href={idea.href}>{idea.title}</a>
					<span class="facts">
						{#if idea.project}<span>{idea.project}</span>{/if}
						<button type="button" class="button quiet above" disabled={saved.busy} aria-label="Make “{idea.title}” a task" onclick={() => start(idea)}>Make a task</button>
					</span>
				</li>
			{/each}
		</ul>
	</details>
{/if}

{#if data.closed.length}
	<details>
		<summary>Finished <span class="count">{data.closed.length}</span></summary>
		<ul class="rows" role="list">
			{#each data.closed as task (task.href)}
				<li class="row opens">
					<a class="name" href={task.href}>{task.title}</a>
					<span class="facts">
						{#if task.status === 'cancelled'}<span>Cancelled</span>{/if}
						{#if task.project}<span>{task.project}</span>{/if}
					</span>
				</li>
			{/each}
		</ul>
	</details>
{/if}

{#if choosing}
	<div class="bar glass" role="group" aria-label="Selection">
		<span class="number" role="status">{picked.length} selected</span>
		<button type="button" class="button primary" disabled={!picked.length} onclick={() => (changing = picked)}>Change</button>
		<button type="button" class="button quiet" onclick={stop}>Cancel</button>
	</div>
{/if}
{#if changing.length}<ChangeTasks tasks={changing} projects={suggested?.suggest ?? projects} {saved} onclose={changed} />{/if}
{#if sorting}<SortSheet title="Later" kind="tasks" cards={unsorted.map(card)} {answers} onclose={sorted} />{/if}
<div class={{ raised: choosing }}><Notice {saved} /></div>

<RecordForm bind:this={sheet} kind="tasks" one="task" form={data.form} preset={project ? { project } : {}} alike={(name) => similarTo(name, known)} saved={added} />

<style>
	/* Over the link that fills the row. */
	.above {
		position: relative;
		z-index: 1;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
	/* A project is a row that opens in place. The whole row takes the tap. */
	.rows > details {
		padding-block: 0;
	}
	.rows > details > summary {
		display: flex;
		align-items: center;
		width: auto;
		min-height: calc(var(--target) + 0.75rem);
		color: inherit;
	}
	.rows > details > summary .name {
		flex: 1;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.rows > details :global(.rows) {
		margin-inline: calc(-1 * var(--inset));
		background: none;
		box-shadow: none;
	}
	.raised {
		--above: 4rem;
	}
	.bar {
		position: fixed;
		z-index: 5;
		inset: auto 0 calc(var(--bar) + 0.75rem);
		display: flex;
		align-items: center;
		gap: 0.5rem;
		width: max-content;
		max-width: calc(100vw - 2rem);
		margin: 0 auto;
		padding: 0.5rem 0.5rem 0.5rem 1.125rem;
		border-radius: 2rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
	}
</style>
