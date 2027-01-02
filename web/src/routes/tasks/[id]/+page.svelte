<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import NoteText from '#lib/note/NoteText.svelte';
	import { blocksOf, inApp, tick } from '#lib/note/note.js';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import ChangeTasks from '#lib/tasks/ChangeTasks.svelte';
	import { EVERY, isEvery } from '#lib/tasks/repeat.js';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';

	let { data } = $props();
	const { record } = $derived(data);
	const value = (name: string) => data.form.find((f) => f.name === name)?.value ?? '';
	const status = $derived(value('status'));
	const repeat = $derived(value('repeat'));
	const place = $derived(data.form.find((f) => f.name === 'remind_place')?.options?.find((o) => o.value && o.value === value('remind_place')));
	const closed = $derived(status === 'done' || status === 'cancelled');
	const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
	let sheet = $state<ReturnType<typeof RecordForm>>();
	const saved = new Saved();
	let changing = $state(false);
	const change = (body: { values?: Record<string, string>; text?: string }, done: string) => saved.change('tasks', [{ id: record.id, revision: record.revision, ...body }], done);
	const move = (to: string, done: string) => change({ values: { status: to } }, done);
	const projects = $derived(data.form.find(({ name }) => name === 'project') as { suggest?: string[] } | undefined);
	const link = $derived(URL.parse(value('url')));

	async function edited(result: { batch: string; name: string; deleted: boolean }) {
		if (result.deleted) return goto('/tasks', { state: { deleted: { name: result.name, batch: result.batch } } });
		[saved.message, saved.batch] = [result.batch ? 'Saved.' : 'Nothing was different.', result.batch];
		await refreshAll();
	}
</script>

<svelte:head><title>{record.name} · Tasks · Sjel</title></svelte:head>

<div class="block">
	<p><a class="back" href="/tasks">Tasks</a></p>
	<OntologyTrail context={data.ontology} mode="crumbs" />
	<div class="page-head">
		<h1>{record.name}</h1>
		<button type="button" class="button" onclick={() => sheet?.open()}>Edit</button>
	</div>
	<p class="facts">
		<span class="tag">{upper(status)}</span>
		{#if value('project')}<span>{#if data.project}<a href={data.project}>{value('project')}</a>{:else}{value('project')}{/if}</span>{/if}
		{#if data.goal && !data.ontology.breadcrumbs.some(({ href }) => href === data.goal!.href)}<span>Goal: <a href={data.goal.href}>{data.goal.name}</a></span>{/if}
		<span>Priority: {value('priority')}</span>
		{#if value('due')}<span>Due {value('due')}</span>{/if}
		{#if isEvery(repeat)}<span>{EVERY[repeat]}</span>{/if}
		{#if value('remind_at')}<span>Reminds {value('remind_at').replace('T', ' ')}</span>{/if}
		{#if place}<span>Reminds at <a href="/places/{encodeURIComponent(place.value)}">{place.label}</a></span>{/if}
		{#if value('minutes')}<span>{value('minutes')} min</span>{/if}
		{#if link?.hostname}<span><a href={link.href} rel="noreferrer">{link.hostname.replace(/^www\./, '')}</a></span>{/if}
	</p>
	{#if value('summary')}<p class="words">{value('summary')}</p>{/if}
	{#if data.similar.length}<p>Similar: {#each data.similar as one, i (one.href)}{i ? ', ' : ''}<a href={one.href}>{one.title}</a>{/each}</p>{/if}
	<p class="actions">
		{#if closed}
			<button type="button" class="button" disabled={saved.busy} onclick={() => move('open', 'Open again.')}>Open again</button>
		{:else if status === 'idea'}
			<button type="button" class="button primary" disabled={saved.busy} onclick={() => move('open', 'A task now.')}>Make a task</button>
		{:else}
			<button type="button" class="button primary" disabled={saved.busy} onclick={() => move('done', 'Done.')}>Done</button>
			{#if status === 'open'}<button type="button" class="button" disabled={saved.busy} onclick={() => move('doing', 'In progress.')}>Start</button>{/if}
			<button type="button" class="button" onclick={() => (changing = true)}>Change…</button>
		{/if}
	</p>
</div>

{#if record.text.trim()}
	<section class="panel" aria-label="Steps and notes">
		<NoteText of={blocksOf(record.text, inApp)} sections ontick={(line, done) => change({ text: tick(record.text, line, done) }, 'Saved.')} />
	</section>
{/if}

<OntologyTrail context={data.ontology} />

<Notice {saved} />
{#if changing && data.row}<ChangeTasks tasks={[data.row]} projects={projects?.suggest ?? []} {saved} onclose={() => (changing = false)} />{/if}

{#key record.id}<RecordForm bind:this={sheet} kind="tasks" one="task" form={data.form} {record} saved={edited} />{/key}

<style>
	.back {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		text-decoration: none;
	}
	h1 {
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.words {
		max-width: 42rem;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
</style>
