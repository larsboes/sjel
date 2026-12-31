<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';
	import type { Saved } from '#lib/life/saved.svelte.js';
	import { monthName } from '#lib/life/scenario.js';
	import Steps from '#lib/life/Steps.svelte';
	import type { CardOf } from '#lib/server/life/cards.js';
	import { counted } from '#lib/ui/text.js';

	let { card, saved }: { card: CardOf<'goals'>; saved: Saved } = $props();
	let texts = $state<Record<string, string>>({});
	/** One ID for each new step, so sending it twice makes one task. */
	const made = new Map<string, string>();

	async function add(event: SubmitEvent, goal: string) {
		event.preventDefault();
		const name = texts[goal]?.trim();
		if (!name) return;
		const id = made.get(goal) ?? crypto.randomUUID();
		made.set(goal, id);
		if (!(await saved.add('tasks', { id, name, values: { goal } }, `Next step: “${name}”.`))) return;
		made.delete(goal);
		texts[goal] = '';
	}
</script>

{#if card.focus.length}
	<ul class="rows" role="list">
		{#each card.focus as goal (goal.id)}
			<li>
				<div class="thumb"><Picture id={goal.picture} /></div>
				<div class="goal">
					<a class="name" href={goal.href}>{goal.name}</a>
					{#if goal.step}
						<Steps steps={[goal.step]} {saved} />
					{:else if goal.project}
						<p class="small">{goal.project.next} <a href={goal.project.href}>{goal.project.name}</a></p>
					{:else}
						<form onsubmit={(event) => add(event, goal.id)}>
							<input class="input" aria-label="Next step for {goal.name}" placeholder="No next step yet" maxlength="200" autocomplete="off" enterkeyhint="done" bind:value={texts[goal.id]} />
							<button class="button" disabled={saved.busy || !texts[goal.id]?.trim()}>Add</button>
						</form>
					{/if}
				</div>
			</li>
		{/each}
	</ul>
{/if}
{#if card.waiting}
	<p><a href="/life/review">Look back</a> · {counted(card.waiting, 'goal')} {card.waiting === 1 ? 'needs' : 'need'} an answer</p>
{/if}
{#if card.attention.length}
	<ul class="small" role="list">
		{#each card.attention as { name, href, reason } (href)}<li><a {href}>{name}</a> · {reason}</li>{/each}
	</ul>
{/if}
{#if card.funding}
	<p class="small">{card.funding.gap === null ? 'The saved funding plan has no gap' : 'First gap of the saved funding plan in ' + monthName(card.funding.gap)} · <a href="/finance/investments#funding">Review scenarios</a></p>
{/if}

<style>
	.rows li {
		display: flex;
		align-items: flex-start;
		gap: 0.875rem;
	}
	.goal {
		flex: 1;
		min-width: 0;
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.875rem;
		height: 2.875rem;
		border-radius: 0.875rem;
	}
	form {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.5rem;
	}
	form .button {
		flex: none;
	}
	.small li {
		line-height: 1.75rem;
	}
</style>
