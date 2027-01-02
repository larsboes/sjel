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
		/** The open tasks of the project. One of them can be the next step. */
		tasks: string[];
		/** Makes a task of the step. */
		onmake: (name: string) => void;
		/** Saves the step and loads the page again. It returns what went wrong. `null` takes a waiting step back. */
		onsave: (next: string | null) => Promise<string>;
	};
	let { was, spans, waiting, tasks, onmake, onsave }: Props = $props();
	const SHOWN = 6;
	let editing = $state(false);
	let text = $state('');
	let message = $state('');
	/** The step when the editor opened. The page can load a newer one behind it, and the owner must see what goes. */
	let seen = $state('');
	const newer = $derived(editing && was !== seen);
	let busy = $state(false);
	let field = $state<HTMLTextAreaElement>();
	let button = $state<HTMLButtonElement>();

	/** The step as the name of a task, which has no signs of a link. */
	const name = $derived(spans.map((span) => span.text).join('').replace(/[[\]|#^\s]+/g, ' ').trim().replace(/\.$/, '').slice(0, 200));
	const isTask = $derived(tasks.some((task) => task.toLowerCase() === name.toLowerCase()));

	async function edit() {
		text = waiting?.next ?? was;
		message = '';
		seen = was;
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
		{#if !editing}
			<div class="actions">
				{#if name && !isTask}<button type="button" class="button quiet" onclick={() => onmake(name)}>Make a task</button>{/if}
				<button bind:this={button} type="button" class="button" aria-describedby="next-step" onclick={edit}>Edit</button>
			</div>
		{/if}
	</div>
	{#if editing}
		<form
			onsubmit={(event) => {
				event.preventDefault();
				save(text);
			}}
		>
			<textarea class="input" bind:this={field} bind:value={text} rows="3" maxlength="500" aria-labelledby="next-step"></textarea>
			{#if newer}<p class="small" role="status">{was ? `Changed in the meantime: “${was}”.` : 'Somebody removed the step in the meantime.'}</p>{/if}
			{#if tasks.length}
				<ul class="tasks" aria-label="Tasks of the project" role="list">
					{#each tasks.slice(0, SHOWN) as task (task)}<li><button type="button" class="chip" disabled={busy} onclick={() => save(task)}>{task}</button></li>{/each}
				</ul>
			{/if}
			<p class="actions">
				<button class="button primary" disabled={busy}>{newer ? 'Replace it' : 'Save'}</button>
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
	.tasks {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		margin-top: 0.375rem;
	}
	.tasks li {
		min-width: 0;
	}
	.tasks .chip {
		max-width: 100%;
		border: 0;
		overflow: hidden;
		text-overflow: ellipsis;
	}
	form .actions {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.5rem;
	}
</style>
