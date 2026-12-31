<script lang="ts">
	import { tick } from 'svelte';
	import type { Span } from '#lib/note/note.js';
	import NoteText from '#lib/note/NoteText.svelte';

	type Props = {
		/** The step without its links. */
		was: string;
		/** The step to show, with its links. */
		spans: Span[];
		/** What the Mac has not written yet. */
		waiting: { next: string; problem: string | null } | null;
		/** Saves the step and loads the page again. It returns what went wrong. `null` takes a waiting step back. */
		onsave: (next: string | null) => Promise<string>;
	};
	let { was, spans, waiting, onsave }: Props = $props();
	let editing = $state(false);
	let text = $state('');
	let message = $state('');
	let busy = $state(false);
	let field = $state<HTMLTextAreaElement>();
	let button = $state<HTMLButtonElement>();

	async function edit() {
		text = waiting?.next ?? was;
		message = '';
		editing = true;
		await tick();
		field?.focus();
	}
	async function close() {
		editing = false;
		await tick();
		button?.focus();
	}
	async function save(next: string | null) {
		busy = true;
		message = await onsave(next);
		if (!message) await close();
		busy = false;
	}
</script>

<section class="block">
	<div class="page-head">
		<h2 id="next-step">Next step</h2>
		{#if !editing}<button bind:this={button} type="button" class="button" aria-describedby="next-step" onclick={edit}>Edit</button>{/if}
	</div>
	{#if editing}
		<form
			onsubmit={(event) => {
				event.preventDefault();
				save(text);
			}}
		>
			<textarea class="input" bind:this={field} bind:value={text} rows="3" maxlength="500" aria-labelledby="next-step"></textarea>
			<p class="actions">
				<button class="button primary" disabled={busy}>Save</button>
				<button type="button" class="button" disabled={busy} onclick={close}>Cancel</button>
			</p>
		</form>
	{:else if spans.length}
		<div class="panel"><NoteText of={[{ type: 'text', spans }]} /></div>
	{:else}
		<p class="muted">No next step.</p>
	{/if}
	<div role="status">
		{#if message}<p>{message}</p>{/if}
		{#if waiting && !editing}
			<p class="small muted">
				{waiting.problem ? `Not in the note: “${waiting.next}”. ${waiting.problem}` : 'The Mac writes this into the note within the hour, while it is awake.'}
				<button type="button" class="button quiet" disabled={busy} onclick={() => save(null)}>{waiting.problem ? 'Dismiss' : 'Take back'}</button>
			</p>
		{/if}
	</div>
</section>

<style>
	textarea {
		width: 100%;
		field-sizing: content;
		min-height: 4lh;
	}
	.actions {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.5rem;
	}
</style>
