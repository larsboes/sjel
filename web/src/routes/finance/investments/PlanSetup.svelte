<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { formatEur, formatPct, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import { answeredIn, emptyDraft, policyToml, splitProblem, type Draft } from '#lib/policy.js';
	import { send } from '#lib/records/send.js';
	import type { SavedDraft } from '#lib/server/finance/draft.js';
	import type { FinanceRisk, FinanceSnapshot } from '#lib/server/overview/finance.js';
	import { QUESTIONS } from './path.js';

	let {
		risk,
		mix,
		custodians,
		reserve,
		answered = $bindable(),
		step = $bindable(),
		ready = $bindable()
	}: {
		risk: FinanceRisk | null;
		/** The classes that the securities already have. */
		mix: NonNullable<FinanceSnapshot['allocation']>['classes'];
		custodians: string[];
		reserve: number | null;
		/** How many questions have an answer. */
		answered: number;
		/** 0 is closed. One more than the questions is the finished file. */
		step: number;
		/** The page knows whether another device has a draft. */
		ready: boolean;
	} = $props();

	/** The homelab has the draft. This tab also holds what is not sent yet, such as an open question without a connection. */
	const STORE = 'investment-plan';
	const API = '/api/finance/draft';
	const later = (days: number) => new Date(Date.now() + days * 86_400_000).toISOString().slice(0, 10);
	const tomorrow = later(1);
	/** The plan needs the names that the securities have on the Mac. The weights stay open, because they are the decision. */
	function blank(): Draft {
		const draft = emptyDraft(custodians, reserve, later(365));
		return mix.length ? { ...draft, targets: mix.map(({ name }) => ({ name, weight: null })) } : draft;
	}
	const held = (name: string) => mix.find((m) => m.name.toLowerCase() === name.trim().toLowerCase())?.actual_pct;

	let draft = $state<Draft>(blank());
	const textOf = () => JSON.stringify({ draft, answered });
	/** The draft that the homelab has, as text, and its revision. */
	let sent = $state(textOf());
	let revision = $state<string | null>(null);
	let note = $state('');
	/** What another device left while this one has changes of its own. Null inside means that it deleted the draft. */
	let other = $state.raw<{ saved: SavedDraft | null }>();
	let copied = $state('');
	let heading = $state<HTMLElement>();

	const securities = $derived(toNumber(risk?.securities_eur));
	const share = $derived(draft.loss && securities ? Math.round((draft.loss / securities) * 100) : null);
	const split = $derived(splitProblem(draft.targets));
	const file = $derived(policyToml(draft));

	onMount(() => {
		try {
			const here = sessionStorage.getItem(STORE);
			// Older versions kept a copy on the device. The homelab takes it over.
			const saved = JSON.parse(here ?? localStorage.getItem(STORE) ?? 'null') as { draft: Draft; step: number; answered?: number; sent?: string; revision?: string | null } | null;
			if (saved) {
				({ draft, step } = saved);
				answered = saved.answered ?? Math.max(0, step - 1);
				sent = saved.sent ?? '';
				revision = saved.revision ?? null;
				settle();
				if (!here) step = 0;
			}
		} catch {
			forget();
		}
		void look().finally(() => (ready = true));
	});
	/** The finished file needs every answer, and a date can be over by now. */
	function settle() {
		recount();
		if (step > QUESTIONS.length) step = Math.min(step, answered + 1);
	}
	$effect(() => {
		if (!step && !answered) return;
		sessionStorage.setItem(STORE, JSON.stringify({ draft, step, answered, sent, revision }));
	});
	function forget() {
		sessionStorage.removeItem(STORE);
		localStorage.removeItem(STORE);
	}

	/** Takes the draft of the homelab, unless this tab has changes that it does not know. */
	async function look() {
		let saved: SavedDraft | null;
		try {
			const response = await fetch(API, { signal: AbortSignal.timeout(5000) });
			if (!response.ok) return;
			({ saved } = (await response.json()) as { saved: SavedDraft | null });
		} catch {
			return;
		}
		const same = (saved?.revision ?? null) === revision;
		// This tab's own draft, whose answer a reload lost. The homelab keeps the order of the fields, so the texts can be compared.
		if (saved && !same && JSON.stringify({ draft: saved.draft, answered: saved.answered }) === textOf()) {
			({ revision } = saved);
			sent = textOf();
			[note, other] = ['', undefined];
			return;
		}
		if (textOf() === sent) {
			if (!same) take(saved);
		} else if (same) void save();
		else other = { saved };
	}
	function take(saved: SavedDraft | null) {
		forget();
		draft = saved?.draft ?? blank();
		answered = saved?.answered ?? 0;
		revision = saved?.revision ?? null;
		sent = textOf();
		if (saved) settle();
		else step = 0;
		note = '';
		other = undefined;
	}
	async function mine() {
		revision = other?.saved?.revision ?? null;
		other = undefined;
		await save();
	}

	/** One after the other, because each one needs the revision of the one before. */
	let queue = Promise.resolve();
	const save = () => (queue = queue.then(write));
	async function write() {
		const text = textOf();
		if (text === sent || other) return;
		const answer = await send<{ revision: string }>('PUT', API, { revision, ...JSON.parse(text) });
		if ('done' in answer) {
			revision = answer.done.revision;
			sent = text;
			note = '';
			localStorage.removeItem(STORE);
		} else if (answer.stale) await look();
		else note = `Only in this tab. ${answer.problem}`;
	}

	/** An earlier answer can be gone after Back. Then its question is the next one again. */
	const recount = () => (answered = Math.min(answered, answeredIn(draft, tomorrow)));
	function pause() {
		recount();
		step = 0;
		void save();
	}

	export async function go(to: number) {
		step = to;
		copied = '';
		await tick();
		heading?.focus();
	}
	function next(event: SubmitEvent) {
		event.preventDefault();
		if (step === 3 && split) return;
		answered = Math.max(answered, step);
		void save();
		void go(step + 1);
	}
	async function discard() {
		await queue;
		const answer = await send('DELETE', API, { revision });
		if ('done' in answer) return take(null);
		note = answer.problem;
		if (answer.stale) await look();
	}
	async function copy() {
		try {
			await navigator.clipboard.writeText(file);
			copied = 'Copied.';
		} catch {
			copied = 'Copying did not work. Select the text and copy it.';
		}
	}
</script>

{#snippet money(id: string, label: string, value: number | null, set: (v: number | null) => void, min = 0, required = true)}
	<div class="field">
		<label for={id}>{label}</label>
		<input
			{id}
			name={id}
			class="input"
			type="number"
			inputmode="decimal"
			step="0.01"
			{min}
			{required}
			{value}
			oninput={(e) => set(Number.isNaN(e.currentTarget.valueAsNumber) ? null : e.currentTarget.valueAsNumber)}
		/>
	</div>
{/snippet}

<svelte:document onvisibilitychange={() => document.visibilityState === 'visible' && ready && look()} />

{#snippet state()}
	<p role="status" class="small muted">{#if note}{note} <button type="button" class="button quiet" onclick={save}>Try again</button>{:else if revision && textOf() === sent}Saved. You can go on with another device.{/if}</p>
{/snippet}

{#if other}
	<div class="setup" role="alert">
		<p><strong>{other.saved ? 'Another device changed the draft.' : 'Another device deleted the draft.'}</strong> This tab has answers that it did not see.</p>
		<div class="actions">
			<button type="button" class="button" onclick={() => take(other!.saved)}>{other.saved ? 'Use the other draft' : 'Delete it here too'}</button>
			<button type="button" class="button" onclick={mine}>Keep this one</button>
		</div>
	</div>
{/if}
{#if step && step <= QUESTIONS.length}
	<form class="setup" aria-labelledby="plan-step" onsubmit={next}>
		<h3 id="plan-step" tabindex="-1" bind:this={heading}><span class="muted">{step} of {QUESTIONS.length}</span> {QUESTIONS[step - 1]!.title}</h3>
		{#if step === 1}
			{@render money('loss', 'How many euros could you lose without having to sell?', draft.loss, (v) => (draft.loss = v), 1)}
			{#if share !== null}<p>That is {share}% of your securities today.</p>{/if}
			{#if risk?.crashes.length}
				<ul class="lines" role="list">
					{#each risk.crashes as c (c.fall_pct)}
						<li class="row">
							<span>If everything falls {formatPct(c.fall_pct)}</span>
							<span class="facts number">
								{#if draft.loss && (toNumber(c.loss_eur) ?? 0) > draft.loss}<span class="tag danger">Over your limit</span>{/if}
								<strong>−{formatWholeEur(c.loss_eur)}</strong>
							</span>
						</li>
					{/each}
				</ul>
				<p class="muted small">A simple model of what you hold today, not a forecast.</p>
			{/if}
		{:else if step === 2}
			{#each draft.goals as goal, i (goal)}
				<fieldset>
					<legend>Goal {i + 1}</legend>
					<div class="field">
						<label for="goal-{i}">What is the money for?</label>
						<input id="goal-{i}" name="goal-{i}" class="input" required maxlength="80" pattern=".*\S.*" bind:value={goal.name} />
					</div>
					<div class="pair">
						<div class="field">
							<label for="goal-day-{i}">Needed by</label>
							<input id="goal-day-{i}" name="goal-day-{i}" class="input" type="date" required min={tomorrow} bind:value={goal.needed_by} />
						</div>
						{@render money(`goal-amount-${i}`, 'Euros (optional)', goal.amount, (v) => (goal.amount = v), 0, false)}
					</div>
					{#if draft.goals.length > 1}
						<div><button type="button" class="button quiet" onclick={() => draft.goals.splice(i, 1)}>Remove goal {i + 1}</button></div>
					{/if}
				</fieldset>
			{/each}
			{#if draft.goals.length < 3}
				<div><button type="button" class="button" onclick={() => draft.goals.push({ name: '', needed_by: '', amount: null })}>Add a goal</button></div>
			{/if}
		{:else if step === 3}
			<div class="pair">
				{@render money('living', 'Living costs a month', draft.living, (v) => (draft.living = v), 0.01)}
				<div class="field">
					<label for="months">Months the reserve should last</label>
					<input id="months" name="months" class="input" type="number" inputmode="numeric" min="0" max="60" step="1" required bind:value={draft.months} />
				</div>
				{@render money('reserve', 'Reserve you have now', draft.reserve, (v) => (draft.reserve = v))}
				{@render money('upcoming', 'Large costs coming up', draft.upcoming, (v) => (draft.upcoming = v))}
				{@render money('monthly', 'To invest each month', draft.monthly, (v) => (draft.monthly = v))}
			</div>
			<fieldset>
				<legend>How to split the investments</legend>
				{#each draft.targets as target, i (target)}
					<div class="part">
						<input class="input" name="part-{i}" aria-label="Name of part {i + 1}" required maxlength="40" pattern=".*\S.*" bind:value={target.name} />
						<input class="input" name="weight-{i}" aria-label="Percent of part {i + 1}" type="number" inputmode="decimal" min="0" max="100" step="0.01" required bind:value={target.weight} />
						<span aria-hidden="true">%</span>
						<button type="button" class="button icon" aria-label="Remove part {i + 1}" disabled={draft.targets.length < 2} onclick={() => draft.targets.splice(i, 1)}>×</button>
						{#if held(target.name)}<small class="muted small">{formatPct(held(target.name))} today</small>{/if}
					</div>
				{/each}
				<div><button type="button" class="button quiet" onclick={() => draft.targets.push({ name: '', weight: null })}>Add a part</button></div>
				<p role="status" class="small">{split}</p>
			</fieldset>
		{:else}
			<fieldset>
				<legend>Who holds your investments?</legend>
				{#each draft.custodians as _, i (i)}
					<div class="part one">
						<input class="input" name="custodian-{i}" aria-label="Institution {i + 1}" required maxlength="80" pattern=".*\S.*" bind:value={draft.custodians[i]} />
						<button type="button" class="button icon" aria-label="Remove institution {i + 1}" disabled={draft.custodians.length < 2} onclick={() => draft.custodians.splice(i, 1)}>×</button>
					</div>
				{/each}
				<div><button type="button" class="button quiet" onclick={() => draft.custodians.push('')}>Add an institution</button></div>
			</fieldset>
			<div class="field">
				<label for="review">Look at the plan again by</label>
				<input id="review" name="review" class="input" type="date" required min={tomorrow} bind:value={draft.review_by} />
			</div>
		{/if}
		{@render state()}
		<div class="actions">
			<button type="submit" class="button primary">{step < QUESTIONS.length ? 'Next' : 'Show my plan'}</button>
			{#if step > 1}<button type="button" class="button" onclick={() => go(step - 1)}>Back</button>{/if}
			<button type="button" class="button quiet" onclick={pause}>Later</button>
		</div>
	</form>
{:else if step}
	<div class="setup">
		<h3 tabindex="-1" bind:this={heading}>Your draft</h3>
		<p>You accept a loss of <strong>{formatEur(draft.loss)}</strong>. It becomes your plan when you do this on the Mac:</p>
		<ol>
			<li>Put the file into <code>~/Library/Application Support/Sjel/Finance</code> as <code>policy.toml</code>. Keep a copy of a file that is already there.</li>
			<li>Run <code>finance/finance policy-check</code>. This page shows the plan after the next upload, and the draft goes.</li>
		</ol>
		<pre>{file}</pre>
		{@render state()}
		<div class="actions">
			<a class="button primary" href="data:application/toml;charset=utf-8,{encodeURIComponent(file)}" download="policy.toml">Download</a>
			<button type="button" class="button" onclick={copy}>Copy</button>
			<button type="button" class="button" onclick={() => go(QUESTIONS.length)}>Back</button>
			<button type="button" class="button quiet" onclick={discard}>Discard</button>
		</div>
		<p role="status" class="small">{copied}</p>
	</div>
{/if}

<style>
	/* A column, not a grid. The page says why. */
	.setup {
		display: flex;
		flex-direction: column;
		gap: 1rem;
		max-width: 38rem;
	}
	h3,
	p,
	ol,
	ul {
		margin: 0;
	}
	h3:focus {
		outline: none;
	}
	[role='status']:empty {
		display: none;
	}
	fieldset {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	legend {
		padding: 0 0 0.5rem;
		font-weight: 580;
	}
	.pair {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(14rem, 100%), 1fr));
		align-items: end;
		gap: 0.75rem;
	}
	.part {
		display: grid;
		grid-template-columns: minmax(0, 1fr) 5.5rem auto var(--target);
		align-items: center;
		gap: 0.5rem;
	}
	.part small {
		grid-column: 1 / -1;
		margin-top: -0.25rem;
	}
	.part.one {
		grid-template-columns: minmax(0, 1fr) var(--target);
	}
	.lines {
		display: grid;
		gap: 0.625rem;
		padding: 0;
		list-style: none;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	ol {
		padding-left: 1.25rem;
		list-style: decimal;
	}
	pre {
		margin: 0;
		padding: 0.75rem;
		overflow-x: auto;
		border-radius: var(--radius-small);
		background: var(--fill);
		font-size: 0.8125rem;
	}
	code {
		overflow-wrap: anywhere;
	}
</style>
