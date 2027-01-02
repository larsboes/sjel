<script lang="ts">
	import { tick } from 'svelte';
	import { refreshAll } from '$app/navigation';
	import { formatPct } from '#lib/finance-format.js';
	import { send } from '#lib/records/send.js';
	import { contentOf, STATE_NAMES } from '#lib/finance-ideas.js';
	import type { Idea, IdeaContent, IdeaState } from '#lib/server/finance/ideas.js';
	import type { Depends, FinanceThemes, UnifiedHolding } from '#lib/server/overview/finance.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import { holders, rowOf } from './holders.js';
	import IdeaSheet from './IdeaSheet.svelte';
	import { change, falls } from './percent.js';

	let { ideas, themes, depends, holdings, tryMix, open: show }: {
		ideas: Idea[];
		themes: FinanceThemes | null;
		depends: Depends | null;
		/** Opens the theme of an idea in Try a mix. */
		tryMix: (theme: string) => void;
		holdings: UnifiedHolding[];
		/** Unfolds the holding that a link names. */
		open: (href: string) => void;
	} = $props();

	const ORDER = Object.keys(STATE_NAMES);
	const sorted = $derived(ideas.toSorted((a, b) => ORDER.indexOf(a.state) - ORDER.indexOf(b.state)));
	const WORDS = [['why', 'Why it could fit'], ['against', 'What speaks against it'], ['wrong', 'What would prove me wrong']] as const;
	const themeOf = (idea: Idea) => themes?.themes.find((t) => t.key === idea.theme);

	/** What the owner holds of the theme already. */
	const held = (idea: Idea) => rowOf(themeOf(idea), depends);
	/** Why no holding shows, so that nothing held and nothing known do not look the same. */
	function unheld(idea: Idea): string {
		const theme = themeOf(idea);
		const key = theme?.sector ? 'sector' : theme?.region ? 'region' : null;
		if (!key || !depends) return '';
		const open = depends[key].unknown_pct;
		return Number(open) > 0 ? `None known. ${formatPct(open)} of your securities have no ${key} yet.` : 'None.';
	}
	function measured(idea: Idea): string {
		const theme = themeOf(idea);
		if (!theme || !themes?.base) return '';
		const { of, deeper, worst } = falls(theme.crashes, themes.base.crashes);
		if (!worst) return 'Too young for a past fall of world shares';
		return `Fell more than world shares in ${deeper} of ${of} falls. The deepest: ${change(worst.own.toFixed(1))} in ${themes.crashes[worst.i]!.name}`;
	}

	/** The open sheet. A new idea gets its id once, so a second try after a lost answer cannot add it twice. `turn` names this opening. */
	let editing = $state.raw<{ turn: number; id: string; idea: Idea | null }>();
	let turn = 0;
	/** What was typed in a sheet that closed without a save. The same sheet starts with it. */
	let kept = $state.raw<{ idea: string | null; id: string; changes: Partial<IdeaContent> }>();
	let busy = $state(false);
	let problem = $state('');
	let message = $state('');
	let undo = $state.raw<{ id: string; revision: number }>();

	async function write(method: 'PUT' | 'POST', body: { id: string; revision: number | null }, done: string): Promise<string> {
		if (busy) return 'The last change still runs.';
		busy = true;
		const answer = await send<{ revision: number }>(method, '/api/finance/ideas', body);
		if (!('problem' in answer) || answer.stale) await refreshAll();
		busy = false;
		if ('problem' in answer) return answer.problem;
		// Without a change there is no new version, and an undo would take back an older one.
		const changed = answer.done.revision !== body.revision;
		message = changed ? done : 'Nothing changed.';
		undo = method === 'PUT' && changed ? { id: body.id, revision: answer.done.revision } : undefined;
		return '';
	}
	async function save(changes: Partial<IdeaContent>, removed = false) {
		const { id, idea } = editing!;
		const content = { ...contentOf(idea), ...changes };
		problem = await write('PUT', { id, revision: idea?.revision ?? null, idea: content, removed } as Parameters<typeof write>[1], removed ? `${content.name} is removed.` : 'Saved.');
		if (problem) {
			// The newest version is on the page now, and a second try is meant. An idea that is gone comes back as a new one.
			const newest = ideas.find((i) => i.id === id);
			if (idea && !newest && !problem.startsWith('No connection')) editing = { ...editing!, id: crypto.randomUUID(), idea: null };
			else if (newest) editing = { ...editing!, idea: newest };
			return;
		}
		kept = editing = undefined;
		if (removed) return;
		// The saved idea opens, and the keys go on from there.
		await tick();
		const card = document.getElementById(`idea-${id}`) as HTMLDetailsElement | null;
		if (card) card.open = true;
		card?.querySelector('summary')?.focus();
	}
	function closed(changes: Partial<IdeaContent>) {
		if (!editing) return;
		kept = Object.keys(changes).length ? { idea: editing.idea?.id ?? null, id: editing.id, changes } : undefined;
		editing = undefined;
	}
	async function takeBack() {
		const failed = await write('POST', undo!, 'Undone.');
		if (failed) message = failed;
	}
	/** The state changes in place. Everything else needs the sheet. */
	async function move(idea: Idea, state: IdeaState) {
		const { id, revision } = idea;
		const failed = await write('PUT', { id, revision, idea: { ...contentOf(idea), state } } as Parameters<typeof write>[1], `${idea.name}: ${STATE_NAMES[state].toLowerCase()}.`);
		if (failed) [message, undo] = [failed, undefined];
	}
	export const add = () => edit(null);
	function edit(idea: Idea | null) {
		problem = '';
		if (kept?.idea !== (idea?.id ?? null)) kept = undefined;
		editing = { turn: ++turn, id: idea?.id ?? kept?.id ?? crypto.randomUUID(), idea };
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
					<details name="idea" id="idea-{idea.id}">
						<summary>
							<span class="name">{idea.name}</span>
							<span class={['tag', { strong: idea.state === 'planned' }]}>{STATE_NAMES[idea.state]}</span>
						</summary>
						<div class="body">
							{#each WORDS.filter(([key]) => idea[key]) as [key, label] (key)}
								<div><h3>{label}</h3><p class="words">{idea[key]}</p></div>
							{/each}
							{#if figures}<div><h3>Measured</h3><p>{figures}.</p></div>{/if}
							{#if own}
								<div>
									<h3>You hold {formatPct(own.exposure_pct)}</h3>
									<p class="held">{#each holders(own.isins, holdings) as h (h.href)}<a href={h.href} onclick={() => show(h.href)}>{h.name}{#if h.pct}{' '}<span class="number">{formatPct(h.pct)}</span>{/if}</a>{/each}</p>
								</div>
							{:else if unheld(idea)}
								<div><h3>You hold</h3><p>{unheld(idea)}</p></div>
							{/if}
							<fieldset aria-label="State of {idea.name}">
								<div class="segments">
									{#each Object.entries(STATE_NAMES) as [value, label] (value)}
										<label><input type="radio" name="state-{idea.id}" {value} checked={idea.state === value} disabled={busy} onchange={() => move(idea, value as IdeaState)} />{label}</label>
									{/each}
								</div>
							</fieldset>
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
	{#key editing.turn}
		<IdeaSheet idea={editing.idea} kept={kept?.changes ?? {}} themes={themes?.themes ?? []} {busy} {problem} save={(changes) => save(changes)} remove={() => save({}, true)} onclose={closed} />
	{/key}
{/if}

<style>
	li {
		border-top: 1px solid var(--line);
	}
	details {
		scroll-margin-top: 1rem;
	}
	fieldset {
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	.held {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1rem;
	}
	.held a {
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
		min-height: var(--target);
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
