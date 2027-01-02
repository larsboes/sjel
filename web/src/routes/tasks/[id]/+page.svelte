<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import NoteText from '#lib/note/NoteText.svelte';
	import { blocksOf, inApp, tick } from '#lib/note/note.js';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Undo from '#lib/records/Undo.svelte';
	import { send } from '#lib/records/send.js';
	import { EVERY, isEvery, nextText } from '#lib/tasks/repeat.js';
	import type { NextTask } from '#lib/server/records/edit.js';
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
	let message = $state('');
	let batch = $state('');
	let busy = $state(false);

	/** One change at a time, because each one needs the revision that the one before made. */
	async function change(body: object, done: string): Promise<boolean> {
		if (busy) return false;
		busy = true;
		const answer = await send<{ batch: string; next?: NextTask[] }>('PATCH', `/api/records/tasks/${encodeURIComponent(record.id)}`, { revision: record.revision, ...body });
		const failed = 'problem' in answer;
		message = failed ? answer.problem : done + nextText(answer.done.next);
		batch = failed ? '' : answer.done.batch;
		if (!failed) await refreshAll();
		busy = false;
		return !failed;
	}
	const move = (to: string, done: string) => change({ values: { status: to } }, done);

	async function saved(result: { batch: string; name: string; deleted: boolean }) {
		if (result.deleted) return goto('/tasks', { state: { deleted: { name: result.name, batch: result.batch } } });
		message = result.batch ? 'Saved.' : 'Nothing was different.';
		batch = result.batch;
		await refreshAll();
	}
</script>

<svelte:head><title>{record.name} · Tasks · Sjel</title></svelte:head>

<div class="block">
	<p><a class="back" href="/tasks">Tasks</a> · <a data-sveltekit-reload href="/explore?at=task:{encodeURIComponent(record.id)}">Connections</a></p>
	<OntologyTrail context={data.ontology} mode="crumbs" />
	<div class="page-head">
		<h1>{record.name}</h1>
		<button type="button" class="button" onclick={() => sheet?.open()}>Edit</button>
	</div>
	<p class="facts">
		<span class="tag">{upper(status)}</span>
		{#if value('project')}<span>{#if data.project}<a href={data.project}>{value('project')}</a>{:else}{value('project')}{/if}</span>{/if}
		<span>Priority: {value('priority')}</span>
		{#if value('due')}<span>Due {value('due')}</span>{/if}
		{#if isEvery(repeat)}<span>{EVERY[repeat]}</span>{/if}
		{#if value('remind_at')}<span>Reminds {value('remind_at').replace('T', ' ')}</span>{/if}
		{#if place}<span>Reminds at <a href="/places/{encodeURIComponent(place.value)}">{place.label}</a></span>{/if}
		{#if value('minutes')}<span>{value('minutes')} min</span>{/if}
	</p>
	{#if value('summary')}<p class="words">{value('summary')}</p>{/if}
	{#if data.similar.length}<p>Similar: {#each data.similar as one, i (one.href)}{i ? ', ' : ''}<a href={one.href}>{one.title}</a>{/each}</p>{/if}
	<p class="actions">
		{#if closed}
			<button type="button" class="button" disabled={busy} onclick={() => move('open', 'Open again.')}>Open again</button>
		{:else if status === 'idea'}
			<button type="button" class="button primary" disabled={busy} onclick={() => move('open', 'A task now.')}>Make a task</button>
		{:else}
			<button type="button" class="button primary" disabled={busy} onclick={() => move('done', 'Done.')}>Done</button>
			{#if status === 'open'}<button type="button" class="button" disabled={busy} onclick={() => move('doing', 'In progress.')}>Start</button>{/if}
		{/if}
	</p>
	<Undo bind:message bind:batch />
</div>

{#if record.text.trim()}
	<section class="panel" aria-label="Steps and notes">
		<NoteText of={blocksOf(record.text, inApp)} sections ontick={(line, done) => change({ text: tick(record.text, line, done) }, 'Saved.')} />
	</section>
{/if}

<OntologyTrail context={data.ontology} />

{#key record.id}<RecordForm bind:this={sheet} kind="tasks" one="task" form={data.form} {record} {saved} />{/key}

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
