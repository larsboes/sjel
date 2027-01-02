<script lang="ts">
	import { toNumber } from '#lib/finance-format.js';
	import type { FinanceSnapshot } from '#lib/server/overview/finance.js';
	import { broken, planSteps, QUESTIONS, waiting, type Step } from './path.js';
	import PlanSetup from './PlanSetup.svelte';

	let { finance, custodians }: { finance: FinanceSnapshot; custodians: string[] } = $props();

	/** Questions with an answer in the draft, which comes from the homelab after the page. */
	let answered = $state(0);
	/** The open question, or 0 while the path itself shows. */
	let asking = $state(0);
	let ready = $state(false);
	let setup = $state<PlanSetup>();
	let heading = $state<HTMLElement>();
	let asked = false;
	// The keys stay here when a question closes.
	$effect(() => {
		if (asked && !asking) heading?.focus();
		asked = asking > 0;
	});
	const policy = $derived(finance.policy);
	const wrong = $derived(broken(policy));
	const steps = $derived(planSteps(finance, answered));
	const next = $derived(steps.find((s) => !s.done));
	const waits = $derived(waiting(finance));
	const open = $derived(policy && !policy.decided && !wrong);
	const HINTS: Record<Step['key'], string> = {
		loss: 'How many euros could you lose without having to sell? The page shows what a fall would cost you today.',
		goals: 'Name one to three goals and when each needs the money.',
		money: 'Your living costs, your reserve, what you invest each month and how you split it.',
		where: 'Confirm who holds your investments, and choose the day to look at the plan again.',
		save: 'Your answers are not on the Mac yet. Put the finished file there.',
		class: 'In Sjel on the Mac, open Finance → Investments → Target and actual and use “Give a Class…”.',
		band: 'On the Mac, write it as band_pp into guide.toml, in percentage points. 5 means that 20% may become 15% or 25%.'
	};
</script>

{#if next}
	{#if !asking}
		<div class="path">
			<svg viewBox="0 0 {steps.length * 20} 4" preserveAspectRatio="none" aria-hidden="true">
				{#each steps as step, i (step.key)}<rect class={{ done: step.done }} x={i * 20} width="18" height="4" />{/each}
			</svg>
			<p class="small muted">Your plan · {steps.filter((s) => s.done).length} of {steps.length} done</p>
			<h3 tabindex="-1" bind:this={heading}>Next: {next.title}</h3>
			{#if next.key === 'save' && wrong && policy}
				<p>The plan file on the Mac is not complete:</p>
				<ul class="bullets">{#each policy.blockers as text (text)}<li>{text}</li>{/each}</ul>
			{:else}
				<p>{HINTS[next.key]}</p>
			{/if}
			{#if open}
				<div><button type="button" class="button primary" disabled={!ready} onclick={() => setup?.go(answered + 1)}>{answered === QUESTIONS.length ? 'Show my plan' : answered ? 'Go on' : 'Decide it now'}</button></div>
			{/if}
			{#if waits.length}<p class="small muted">Waits for this: {new Intl.ListFormat('en-GB').format(waits)}.</p>{/if}
			<details>
				<summary class="small">All {steps.length} steps</summary>
				<ol>
					{#each steps as step (step.key)}
						<li class={{ done: step.done }} aria-current={step === next ? 'step' : undefined}>
							<span aria-hidden="true">{step.done ? '✓' : '○'}</span>
							{step.title}<span class="muted small">{step.done ? 'done' : step === next ? 'next' : QUESTIONS.some((q) => q.key === step.key) ? '' : 'on the Mac'}</span>
						</li>
					{/each}
				</ol>
			</details>
		</div>
	{/if}
	{#if open}
		<PlanSetup bind:this={setup} bind:answered bind:step={asking} bind:ready risk={finance.risk} mix={finance.allocation?.classes ?? []} {custodians} reserve={toNumber(finance.guide?.money?.reserve?.have_eur)} />
	{/if}
{/if}

<style>
	.path {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.5rem;
	}
	svg {
		width: 100%;
		height: 0.25rem;
		margin-top: 0.25rem;
	}
	rect {
		fill: var(--fill-strong);
	}
	rect.done {
		fill: var(--accent);
	}
	h3:focus {
		outline: none;
	}
	.bullets {
		padding-inline-start: 1.25rem;
		list-style: disc;
	}
	summary {
		min-height: var(--target);
		align-content: center;
		cursor: pointer;
	}
	ol {
		display: grid;
		gap: 0.5rem;
		padding-bottom: 0.5rem;
	}
	li[class] {
		display: flex;
		align-items: baseline;
		gap: 0.625rem;
	}
	ol span:first-child {
		color: var(--accent);
	}
	li.done {
		color: var(--muted);
	}
	li[aria-current] {
		font-weight: 600;
	}
</style>
