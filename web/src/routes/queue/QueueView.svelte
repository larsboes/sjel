<script lang="ts">
	import { SvelteMap, SvelteSet } from 'svelte/reactivity';
	import { DONE, FOLLOW_MS, PROBLEMS } from '#lib/queue/actions.js';
	import type { Action, Job, Problem, Queue } from '#lib/queue/model.js';
	import { ago, counts, group, headline, jobsOn } from '#lib/queue/view.js';
	import JobRow from './JobRow.svelte';
	import Machines from './Machines.svelte';

	type Props = {
		/** `undefined` before the first answer, and `null` without live data. */
		queue: Queue | null | undefined;
		now: number;
		lastContact: number | undefined;
		send: (job: Job, action: Action) => Promise<Problem | null>;
		refresh: () => Promise<void>;
	};
	let { queue, now, lastContact, send, refresh }: Props = $props();

	/** Seconds that the answer to an action stays on the page. */
	const NOTE_FOR = 30;

	let selected = $state('');
	const machine = $derived(queue && queue.nodes.length > 1 && queue.nodes.some((n) => n.name === selected) ? selected : '');
	const all = $derived(queue && group(queue.jobs, now));
	const groups = $derived(all && jobsOn(all, machine));
	const controls = $derived(queue?.jobs.some(({ actions }) => actions.length) ?? false);

	// By job ID and outside the rows, so they survive a job that moves to another section.
	const open = new SvelteSet<string>();
	const pending = new SvelteMap<string, Action>();
	let confirming = $state<string>();
	let note = $state<{ id: string; text: string; at: number }>();
	const shownNote = $derived(note && now - note.at < NOTE_FOR ? note : undefined);
	/** The finished jobs are often closed, so a note about one of them stands at the top. */
	const noteHasRow = $derived(
		groups && [groups.failed, groups.running, groups.waiting].flat().some(({ id }) => id === shownNote?.id)
	);

	async function act(job: Job, action: Action) {
		if (pending.has(job.id)) return;
		confirming = undefined;
		note = undefined;
		pending.set(job.id, action);
		const problem = await send(job, action);
		note = { id: job.id, text: problem ? PROBLEMS[problem] : DONE[action], at: now };
		if (problem) pending.delete(job.id);
		await refresh();
		if (problem) return;
		await new Promise((resolve) => setTimeout(resolve, FOLLOW_MS));
		await refresh();
		pending.delete(job.id);
	}

	// A control that moves or goes away takes the focus with it. Give it back to the same control, or to the row of the job.
	let page: HTMLElement;
	let heading: HTMLElement;
	let focused = '';
	$effect.pre(() => {
		void [queue, confirming, pending.size];
		const active = document.activeElement;
		if (active?.id && page?.contains(active)) focused = active.id;
	});
	$effect(() => {
		void [queue, confirming, pending.size];
		if (document.activeElement !== document.body) focused = '';
		if (!focused) return;
		const [control, job] = focused.split(':');
		const next = [focused, ...(control === 'keep' ? [`cancel:${job}`] : []), `row:${job}`];
		const target = next.map((id) => document.getElementById(id)).find((element) => element);
		// Without live data there are no rows. The next list can have it again.
		if (!queue) return;
		target?.focus({ preventScroll: true });
		// The job is gone, or it is in the closed list of finished jobs.
		if (document.activeElement === document.body) heading.focus({ preventScroll: true });
		focused = '';
	});
</script>

{#snippet row(job: Job)}
	<JobRow
		{job}
		{machine}
		{now}
		{controls}
		note={shownNote?.id === job.id ? shownNote.text : ''}
		pending={pending.get(job.id)}
		confirming={confirming === job.id && job.state === 'running'}
		bind:open={() => open.has(job.id), (value) => void (value ? open.add(job.id) : open.delete(job.id))}
		confirm={(ask) => (confirming = ask ? job.id : undefined)}
		act={(action) => act(job, action)}
	/>
{/snippet}

{#snippet section(title: string, jobs: Job[], failed = false)}
	{#if jobs.length}
		<section class="block">
			<h2 class={{ failed }}>{title} <span class="count">{jobs.length}</span></h2>
			<ul class="rows" role="list">
				{#each jobs as job (job.id)}{@render row(job)}{/each}
			</ul>
		</section>
	{/if}
{/snippet}

<div class="page" bind:this={page}>
	<header>
		<div class="title">
			<h1 tabindex="-1" bind:this={heading}>Queue</h1>
			{#if queue === undefined}
				<span class="small muted">Checking…</span>
			{:else if queue && lastContact !== undefined}
				<span class="small muted number live"><i></i>Live, {ago(now - lastContact)}</span>
			{/if}
		</div>
		{#if all}
			<p class="summary">{headline(all, now)}</p>
		{:else if queue === null}
			<p class="notice">
				<strong>No live data.</strong>
				{#if lastContact !== undefined}Last contact {ago(now - lastContact)}.{/if}
				The page keeps trying.
			</p>
		{/if}
		{#if shownNote && !noteHasRow}<p class="small">{shownNote.text}</p>{/if}
	</header>
	<!-- It changes only when a job starts, ends or arrives, or after an action. -->
	<p class="visually-hidden" role="status">
		{#if queue === null}No live data.{:else if groups}{counts(groups)}.{/if}
		{shownNote?.text}
	</p>

	{#if queue && groups && all}
		{@render section('Failed', groups.failed, true)}
		{#if queue.nodes.length}<Machines {queue} groups={all} {now} />{/if}
		{#if queue.nodes.length > 1}
			<div class="row tight">
				<select class="input" aria-label="Jobs by machine" value={machine} onchange={(e) => {
					selected = e.currentTarget.value;
					confirming = undefined;
				}}>
					<option value="">All machines</option>
					{#each queue.nodes as node (node.name)}
						<option value={node.name}>{node.name}</option>
					{/each}
				</select>
				{#if machine && !groups.running.length && !groups.waiting.length}
					<span class="small muted">No active jobs</span>
				{/if}
			</div>
		{/if}
		{@render section('Running', groups.running)}
		{@render section('Waiting', groups.waiting)}
		{#if groups.finished.length}
			<details>
				<summary class="name">Finished ({groups.finished.length})</summary>
				<ul class="rows" role="list">
					{#each groups.finished as job (job.id)}{@render row(job)}{/each}
				</ul>
			</details>
		{/if}
	{/if}
</div>

<style>
	.page {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
	}
	header {
		display: grid;
		gap: 0.5rem;
	}
	.title {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
	}
	.live {
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
	}
	.live i {
		width: 0.5rem;
		height: 0.5rem;
		border-radius: 50%;
		background: var(--accent);
	}
	.failed {
		color: var(--danger);
	}
	.block {
		gap: 0.125rem;
	}
	summary {
		width: fit-content;
		line-height: 2.75rem;
		color: var(--accent);
		cursor: pointer;
	}
	@media (width >= 56rem) {
		.page {
			gap: 2rem;
		}
		.summary {
			font-size: 1.125rem;
		}
	}
</style>
