<script lang="ts">
	import { tick } from 'svelte';
	import { refreshAll } from '$app/navigation';
	import type { Block } from '#lib/note/note.js';
	import NoteText from '#lib/note/NoteText.svelte';
	import { send } from '#lib/records/send.js';

	type Props = {
		note: string;
		was: string;
		blocks: Block[];
		waiting: { id: string; was: string; body: string; problem: string | null } | null;
	};
	let { note, was, blocks, waiting }: Props = $props();
	let editing = $state(false);
	let busy = $state(false);
	let original = $state('');
	let draft = $state('');
	let message = $state('');
	let field = $state<HTMLTextAreaElement>();
	let button = $state<HTMLButtonElement>();

	async function edit() {
		original = draft = was;
		message = '';
		editing = true;
		await tick();
		field?.focus();
	}
	async function close() {
		editing = false;
		message = '';
		await tick();
		button?.focus();
	}
	async function save(body: string | null) {
		busy = true;
		const answer = await send('POST', '/api/projects/text', { note, was: original, body, dismiss: waiting?.id ?? '' });
		if ('problem' in answer) message = answer.problem;
		else {
			await refreshAll();
			await close();
		}
		busy = false;
	}
</script>

<section class="block" aria-label="Plan">
	<div class="page-head">
		<h2>Plan</h2>
		{#if !editing && !waiting}<button class="button" bind:this={button} onclick={edit}>Edit text</button>{/if}
	</div>
	{#if editing}
		<label for="project-text" class="small">Project text · Markdown</label>
		<textarea class="input" id="project-text" rows="12" bind:this={field} bind:value={draft} maxlength="128000" disabled={busy}></textarea>
		<div class="actions">
			<button class="button primary" disabled={busy || !draft.trim() || draft === original} onclick={() => save(draft)}>Save text</button>
			<button class="button" disabled={busy} onclick={close}>Cancel</button>
		</div>
		<details>
			<summary>Preview</summary>
			<div class="panel"><NoteText of={draft} sections /></div>
		</details>
	{:else}
		{#if waiting?.problem || (waiting && waiting.was !== was && waiting.body !== was)}
			<p>{waiting.problem ?? 'The note changed. The Mac will check your edit.'} The current note is below.</p>
			<details>
				<summary>Review your submitted text</summary>
				<textarea class="input" readonly aria-label="Submitted text" rows="8" value={waiting.body}></textarea>
				{#if waiting.problem}<button class="button" disabled={busy} onclick={() => save(null)}>Dismiss this edit</button>{/if}
			</details>
		{:else if waiting}
			<p class="small muted" role="status">Waiting for the Mac to write this text into the note. It checks every hour while awake.</p>
		{/if}
		{#if blocks.length}<div class="panel"><NoteText of={blocks} sections /></div>{:else}<p class="muted">No plan yet.</p>{/if}
	{/if}
	{#if message}<p role="alert">{message}</p>{/if}
</section>

<style>
	textarea.input {
		min-height: 10lh;
		line-height: 1.5;
		margin-block: 0.4rem;
	}
	.actions {
		display: flex;
		gap: 0.5rem;
	}
	details {
		margin-block: 0.75rem;
	}
</style>
