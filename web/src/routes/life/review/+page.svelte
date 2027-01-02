<script lang="ts">
	import { invalidateAll } from '$app/navigation';
	import Notice from '#lib/life/Notice.svelte';
	import Picture from '#lib/life/Picture.svelte';
	import { Saved, upper } from '#lib/life/saved.svelte.js';
	import { send } from '#lib/records/send.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	const saved = new Saved();
	const goal = $derived(data.goals[0]);
	const next = $derived(data.years.next);
	/** The goal with its new words. A reload must not change them, or put another goal in its place. */
	let rewording = $state<{ id: string; revision: string; name: string }>();
	let undoing = $state(false);

	async function undoBatch(batch: string) {
		if (undoing) return;
		undoing = true;
		const answer = await send<{ undone: number }>('POST', '/api/records/undo', { batch });
		undoing = false;
		if ('problem' in answer) saved.message = answer.problem;
		else {
			saved.message = answer.done.undone > 0 ? 'Change undone.' : 'Nothing could be undone.';
			await invalidateAll();
		}
	}

	const answer = (values: Record<string, string>, done: string) => saved.change('goals', [{ id: goal!.id, revision: goal!.revision, values }], done);
	async function reword(event: SubmitEvent) {
		event.preventDefault();
		const { id, revision, name } = rewording!;
		if (await saved.change('goals', [{ id, revision, name: name.trim(), values: { by: String(next) } }], `Kept for ${next} in new words.`)) rewording = undefined;
		// A newer change of the goal was refused and is on the page now. The second try is meant.
		else if (rewording) rewording.revision = data.goals.find((g) => g.id === id)?.revision ?? revision;
	}
</script>

<svelte:head><title>Look back · Life · Sjel</title></svelte:head>

<div class="page">
	<p class="top"><a class="back" href="/life">Life</a>{#if goal}<span class="muted number">{counted(data.goals.length, 'goal')} left</span>{/if}</p>
	{#if goal}
		<article>
			<Picture id={goal.picture} large />
			<div class="pane">
				<p class="muted small number">{[upper(goal.area), `Until the end of ${goal.by}`].filter(Boolean).join(' · ')}</p>
				<h1>{goal.name}</h1>
				{#if goal.doneWhen}<p class="when"><span class="muted">Done when:</span> {goal.doneWhen}</p>{/if}
				<p>Does this still matter to you?</p>
			</div>
		</article>
		<div class="answers">
			<button type="button" class="button" disabled={saved.busy} onclick={() => answer({ status: 'done' }, 'Done.')}><Icon name="check" />Done</button>
			<button type="button" class="button" disabled={saved.busy} onclick={() => answer({ by: String(next) }, `Kept for ${next}.`)}><Icon name="star" />Keep</button>
			<button type="button" class="button" disabled={saved.busy} onclick={() => (rewording = { id: goal.id, revision: goal.revision, name: goal.name })}><Icon name="edit" />Reword</button>
			<button type="button" class="button" disabled={saved.busy} onclick={() => answer({ status: 'dropped' }, 'Let go.')}><Icon name="right" />Let go</button>
		</div>
	{:else}
		<h1>{data.years.ending} is sorted</h1>
		<p class="muted">What you kept is under Goals.</p>
		<p><a class="button primary" href="/life/board">Collect for {next}</a></p>
	{/if}

	{#if data.activity.length > 0}
		<details class="activity">
			<summary>Recent changes <span class="muted number">{data.activity.length}</span></summary>
			<ul role="list">
				{#each data.activity as item (item.id)}
					<li>
						<span class="act-meta">
							{#if item.type === 'record'}
								<span>{item.kind} {item.action}</span>
								<span class="muted small">{item.changedAt.slice(0, 10)} · {item.login}</span>
							{:else if item.type === 'link'}
								<span>{item.active ? 'Linked' : 'Unlinked'} · {item.label}</span>
								<span class="muted small">{item.changedAt.slice(0, 10)} · {item.login}</span>
							{:else}
								<span>Trip revision {item.revision}</span>
								<span class="muted small">{item.changedAt.slice(0, 10)}</span>
							{/if}
						</span>
						{#if item.type === 'record' && item.canUndo}
							<button type="button" class="button quiet small" disabled={undoing} onclick={() => undoBatch(item.batch)}>Undo</button>
						{/if}
					</li>
				{/each}
			</ul>
		</details>
	{/if}
</div>

<Notice {saved} />
{#if rewording}
	<Sheet title="In new words" onclose={() => (rewording = undefined)}>
		<form onsubmit={reword}>
			<div class="field"><label for="reword">Goal for {next}</label><input id="reword" class="input" maxlength="200" autocomplete="off" required bind:value={rewording.name} /></div>
			{#if saved.message && !saved.batch}<p class="notice" role="alert">{saved.message}</p>{/if}
			<button class="button primary" disabled={saved.busy}>Keep it</button>
		</form>
	</Sheet>
{/if}

<style>
	.page {
		display: grid;
		grid-template-columns: minmax(0, 34rem);
		justify-content: center;
		gap: 0.75rem;
	}
	.top {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}
	.back {
		line-height: var(--target);
		text-decoration: none;
	}
	article {
		position: relative;
		display: flex;
		flex-direction: column;
		justify-content: flex-end;
		min-height: min(28rem, 54svh);
		padding: 0.75rem;
		border-radius: 2rem;
		box-shadow: var(--raise);
	}
	.pane {
		position: relative;
		display: grid;
		gap: 0.375rem;
		padding: 1.125rem;
	}
	h1 {
		font-size: 1.75rem;
		overflow-wrap: anywhere;
	}
	.when {
		overflow-wrap: anywhere;
		white-space: pre-line;
	}
	.activity {
		margin-top: 1rem;
		border-top: 1px solid var(--line);
	}
	.activity summary {
		display: flex;
		align-items: center;
		justify-content: space-between;
		min-height: var(--target);
		font-weight: 550;
		cursor: pointer;
	}
	.activity ul {
		list-style: none;
		padding: 0;
		margin: 0;
	}
	.activity li {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		padding-block: 0.45rem;
		border-top: 1px solid var(--line);
	}
	.act-meta {
		display: grid;
		gap: 0.1rem;
		text-transform: capitalize;
	}
	.answers {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(4.5rem, 1fr));
		gap: 0.5rem;
	}
	.answers .button {
		flex-direction: column;
		gap: 0.125rem;
		min-height: 4rem;
		padding: 0;
		border-radius: 1.25rem;
		background: var(--card);
		box-shadow: var(--raise);
		font-size: 0.8125rem;
	}
	form {
		display: grid;
		gap: 1rem;
	}
</style>
