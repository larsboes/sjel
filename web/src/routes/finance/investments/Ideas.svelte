<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import { formatPct } from '#lib/finance-format.js';
	import { send } from '#lib/records/send.js';
	import type { Idea, IdeaContent } from '#lib/server/finance/ideas.js';
	import type { Depends, FinanceThemes } from '#lib/server/overview/finance.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import IdeaSheet from './IdeaSheet.svelte';
	import { change, falls } from './percent.js';
	import { STATE_NAMES } from './states.js';

	let { ideas, themes, depends, tryMix }: {
		ideas: Idea[];
		themes: FinanceThemes | null;
		depends: Depends | null;
		/** Opens the theme of an idea in Try a mix. */
		tryMix: (theme: string) => void;
	} = $props();

	const ORDER = Object.keys(STATE_NAMES);
	const sorted = $derived(ideas.toSorted((a, b) => ORDER.indexOf(a.state) - ORDER.indexOf(b.state)));
	const WORDS = [['why', 'Why it could fit'], ['against', 'What speaks against it'], ['wrong', 'What would prove me wrong']] as const;
	const themeOf = (idea: Idea) => themes?.themes.find((t) => t.key === idea.theme);

	/** What the owner holds of the theme already. Nothing when no security names its sector or region. */
	function held(idea: Idea): string | null {
		const theme = themeOf(idea);
		for (const key of ['sector', 'region'] as const) {
			const row = theme?.[key] && depends?.[key].rows.find((r) => r.name === theme[key]);
			if (row) return formatPct(row.exposure_pct);
		}
		return null;
	}
	function measured(idea: Idea): string {
		const theme = themeOf(idea);
		if (!theme || !themes?.base) return '';
		const { of, deeper, worst } = falls(theme.crashes, themes.base.crashes);
		if (!worst) return 'Too young for a past fall of world shares';
		return `Fell more than world shares in ${deeper} of ${of} falls. The deepest: ${change(worst.own.toFixed(1))} in ${themes.crashes[worst.i]!.name}`;
	}

	/** The open sheet. A new idea gets its id once, so a second try after a lost answer cannot add it twice. */
	let editing = $state.raw<{ id: string; idea: Idea | null }>();
	let busy = $state(false);
	let problem = $state('');
	let message = $state('');
	let undo = $state.raw<{ id: string; revision: number }>();

	async function write(method: 'PUT' | 'POST', body: object, id: string, done: string): Promise<string> {
		if (busy) return 'The last change still runs.';
		busy = true;
		const answer = await send<{ revision: number }>(method, '/api/finance/ideas', body);
		if (!('problem' in answer) || answer.stale) await refreshAll();
		busy = false;
		if ('problem' in answer) return answer.problem;
		message = done;
		undo = method === 'PUT' ? { id, revision: answer.done.revision } : undefined;
		return '';
	}
	async function save(content: IdeaContent, removed = false) {
		const { id, idea } = editing!;
		problem = await write('PUT', { id, revision: idea?.revision ?? null, idea: content, removed }, id, removed ? `${content.name} is removed.` : 'Saved.');
		// After a change from another device the newest version is on the page. What was typed stays, and a second try is meant.
		editing = problem ? { id, idea: ideas.find((i) => i.id === id) ?? idea } : undefined;
	}
	function remove() {
		const { name, state, theme, why, against, wrong, note } = editing!.idea!;
		void save({ name, state, theme, why, against, wrong, note }, true);
	}
	async function takeBack() {
		const failed = await write('POST', undo!, undo!.id, 'Undone.');
		if (failed) message = failed;
	}
	function edit(idea: Idea | null) {
		problem = '';
		editing = { id: idea?.id ?? crypto.randomUUID(), idea };
	}
</script>

<section class="panel block" aria-labelledby="ideas-title">
	<div class="row tight">
		<h2 id="ideas-title">Ideas{#if ideas.length}{' '}<span class="count">{ideas.length}</span>{/if}</h2>
		<button type="button" class="button quiet" onclick={() => edit(null)}>Add an idea</button>
	</div>
	<div role="status">
		{#if message}<p class="small done">{message}{#if undo}{' '}<button type="button" class="button quiet" disabled={busy} onclick={takeBack}>Undo</button>{/if}</p>{/if}
	</div>
	{#if sorted.length}
		<ul role="list">
			{#each sorted as idea (idea.id)}
				{const own = $derived(held(idea))}
				{const figures = $derived(measured(idea))}
				<li>
					<details name="idea">
						<summary>
							<span class="name">{idea.name}</span>
							{#if own}<span class="muted small number">You hold {own}</span>{/if}
							<span class={['tag', { strong: idea.state === 'planned' }]}>{STATE_NAMES[idea.state]}</span>
						</summary>
						<div class="body">
							{#each WORDS.filter(([key]) => idea[key]) as [key, label] (key)}
								<div><h3>{label}</h3><p class="words">{idea[key]}</p></div>
							{/each}
							{#if figures}<div><h3>Measured</h3><p>{figures}.</p></div>{/if}
							<div class="actions">
								{#if figures}<button type="button" class="button" onclick={() => tryMix(idea.theme)}>Try a mix</button>{/if}
								{#if idea.note}<a class="button quiet" href={idea.note} target={idea.note.startsWith('https') ? '_blank' : undefined} rel="noreferrer">Open the note</a>{/if}
								<button type="button" class="button icon" aria-label="Change {idea.name}" onclick={() => edit(idea)}><Icon name="edit" /></button>
							</div>
						</div>
					</details>
				</li>
			{/each}
		</ul>
	{:else}
		<p class="muted">No idea yet.</p>
	{/if}
</section>

{#if editing}
	{#key editing.id}
		<IdeaSheet idea={editing.idea} themes={themes?.themes ?? []} {busy} {problem} save={(content) => save(content)} {remove} onclose={() => (editing = undefined)} />
	{/key}
{/if}

<style>
	li {
		border-top: 1px solid var(--line);
	}
	summary {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0.125rem 0.5625rem;
		min-height: 2.75rem;
		padding-block: 0.6875rem;
		cursor: pointer;
	}
	summary::before {
		align-self: center;
		margin-right: 0;
	}
	summary .name {
		flex: 1 1 8rem;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.body {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
		max-width: 44rem;
		padding-block: 0.25rem 1.25rem;
	}
	h3 {
		color: var(--muted);
		font-size: 0.8125rem;
	}
	.words {
		white-space: pre-line;
		overflow-wrap: anywhere;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}
	.done {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
	}
	[role='status']:not(:has(p)) {
		position: absolute;
	}
</style>
