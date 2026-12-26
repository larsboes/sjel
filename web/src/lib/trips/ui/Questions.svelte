<script lang="ts">
	import type { Question } from '../model.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import type { Planner } from './planner.svelte.js';

	let { planner }: { planner: Planner } = $props();
	const uid = $props.id();
	const locked = $derived(planner.readonly);
	const all = $derived(planner.view.plan.questions);
	const open = $derived(all.filter((q) => !q.answer.trim()));
	const decided = $derived(all.filter((q) => q.answer.trim()));
	let text = $state('');
	async function add(event: SubmitEvent) {
		event.preventDefault();
		const typed = text.trim();
		if (!typed) return;
		text = '';
		if (await planner.change('Question added', [{ type: 'add_question', question: { id: crypto.randomUUID(), text: typed, answer: '' } }])) text ||= typed;
	}
</script>

{#snippet list(questions: Question[])}
	<ul class="rows" role="list">
		{#each questions as question (question.id)}
			<li>
				<div class="line">
					<p>{question.text}</p>
					{#if !locked}<button type="button" class="button icon" aria-label="Remove the question {question.text}" onclick={() => planner.change('Question removed', [{ type: 'remove_question', question_id: question.id }])}><Icon name="close" /></button>{/if}
				</div>
				{#if !locked || question.answer}
					<Field label="Answer to {question.text}" hideLabel plain readonly={locked} value={question.answer} onsave={(answer) => planner.change('Answer saved', [{ type: 'update_question', question_id: question.id, changes: { answer } }], { quiet: true })} input={{ placeholder: 'Write the answer', maxlength: 2000 }} />
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

<section class="block">
	<h2>Open questions{#if open.length}&nbsp;<span class="muted number">{open.length}</span>{/if}</h2>
	{#if open.length}{@render list(open)}{:else}<p class="muted">{decided.length ? 'Everything is decided.' : 'Nothing to decide yet.'}</p>{/if}
	{#if !locked}
		<form onsubmit={add}>
			<label class="visually-hidden" for="{uid}-add">New question</label>
			<input id="{uid}-add" class="input" bind:value={text} maxlength="500" autocomplete="off" enterkeyhint="done" placeholder="What is still open?" />
			<button class="button">Add</button>
		</form>
	{/if}
	{#if decided.length}<details><summary>Decided ({decided.length})</summary>{@render list(decided)}</details>{/if}
</section>

<style>
	.line {
		display: flex;
		align-items: start;
		justify-content: space-between;
		gap: 0.5rem;
	}
	.line p {
		padding-block: 0.5rem 0;
	}
	.line .button {
		flex: none;
		margin-right: -0.5rem;
	}
	h2 .number {
		font-size: 0.875rem;
		font-weight: 450;
	}
	form {
		display: flex;
		gap: 0.5rem;
	}
	form .input {
		flex: 1;
		min-width: 0;
	}
	summary {
		min-height: var(--target);
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
</style>
