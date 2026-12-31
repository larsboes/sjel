<script lang="ts">
	import type { Saved } from '#lib/life/saved.svelte.js';
	import type { CardOf } from '#lib/server/life/cards.js';

	type Idea = CardOf<'ideas'>['ideas'][number];
	let { ideas, saved }: { ideas: Idea[]; saved: Saved } = $props();
	const LIMIT = 5;

	const answer = (idea: Idea, status: string, done: string) => saved.change('tasks', [{ ...idea.record, values: { status } }], `${done}: “${idea.name}”.`);
</script>

{#snippet list(rows: Idea[])}
	<ul class="rows" role="list">
		{#each rows as idea (idea.href)}
			<li>
				<a class="name" href={idea.href}>{idea.name}</a>
				{#if idea.project || idea.summary}<p class="facts">{#if idea.project}<span>{idea.project}</span>{/if}{#if idea.summary}<span>{idea.summary}</span>{/if}</p>{/if}
				<div class="answers" role="group" aria-label="Answers for {idea.name}">
					<button type="button" class="button" disabled={saved.busy} onclick={() => answer(idea, 'open', 'Now a task')}>Make a task</button>
					<button type="button" class="button" disabled={saved.busy} onclick={() => answer(idea, 'cancelled', 'Dropped')}>Drop</button>
				</div>
			</li>
		{/each}
	</ul>
{/snippet}

{@render list(ideas.slice(0, LIMIT))}
{#if ideas.length > LIMIT}
	<details>
		<summary>{ideas.length - LIMIT} more</summary>
		{@render list(ideas.slice(LIMIT))}
	</details>
{/if}
