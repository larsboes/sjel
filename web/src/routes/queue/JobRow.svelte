<script lang="ts">
	import type { Action, Job } from '#lib/queue/model.js';
	import StateIcon from '#lib/queue/StateIcon.svelte';
	import { ago, rowText, stateText, waitingText } from '#lib/queue/view.js';

	type Props = {
		job: Job;
		machine: string;
		now: number;
		/** Some job in the list takes actions, so each row keeps the room for them. */
		controls: boolean;
		note: string;
		pending: Action | undefined;
		confirming: boolean;
		open: boolean;
		confirm: (ask: boolean) => void;
		act: (action: Action) => void;
	};
	let { job, machine, now, controls, note, pending, confirming, open = $bindable(), confirm, act }: Props = $props();

	const LABELS: Record<Action, string> = { cancel: 'Cancel', retry: 'Retry', 'move-up': 'Move up' };
	const BUSY: Record<Action, string> = { cancel: 'Cancelling…', retry: 'Adding…', 'move-up': 'Moving…' };
	const ORDER: Action[] = ['move-up', 'retry', 'cancel'];

	/** A phone shows the name without its group, as the Projects page does. The details have all of it. */
	const group = $derived(job.project.slice(0, job.project.lastIndexOf('/') + 1));
	const text = $derived(rowText(job, now, machine));
	const actions = $derived(ORDER.filter((action) => job.actions.includes(action)));
	/** The pressed button stays until the answer, also when the job does not offer it any more. */
	const buttons = $derived(pending && !actions.includes(pending) ? [pending] : actions);
	const label = (action: Action) => (pending === action ? BUSY : LABELS)[action];
	const at = (time: number) =>
		new Date(time * 1000).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' });

	const estimate = $derived.by(() => {
		const queued = job.state === 'queued';
		if (!job.estimate) return queued || job.state === 'running' ? 'None' : '';
		const { node, startAt, endAt } = job.estimate;
		return queued ? `${node}, about ${at(startAt)} to ${at(endAt)}` : `Ends at about ${at(endAt)}`;
	});
	const facts = $derived.by(() => {
		const { submittedAt, startedAt, endedAt, node, needs, platforms, waiting, reason } = job;
		const rows = [
			['Project', job.project],
			['Waits for', waiting.map(waitingText).join(', ')],
			['Reason', reason],
			['Submitted', submittedAt === null ? '' : ago(now - submittedAt)],
			['Started', startedAt === null ? '' : ago(now - startedAt)],
			['Ended', endedAt === null ? '' : ago(now - endedAt)],
			['Machine', node ?? ''],
			['Estimate', estimate],
			['Platform', platforms.join(' or ')],
			['Needs', needs.join(', ')]
		] as const;
		return rows.filter(([, value]) => value);
	});

	function press(action: Action) {
		if (pending) return;
		if (action === 'cancel' && job.state === 'running') confirm(true);
		else act(action);
	}
	const focus = (element: HTMLElement) => element.focus({ preventScroll: true });
</script>

<li class={{ open: open || confirming || pending, controls }}>
	<details bind:open>
		<summary id="row:{job.id}">
			<span class={['mark', job.state]}>
				{#if job.state === 'queued'}<i>{job.position ?? ''}</i>
				{:else if job.state === 'running'}<i></i>
				{:else}<StateIcon state={job.state} />
				{/if}
				<span class="visually-hidden">{stateText(job.state)}</span>
			</span>
			<span class="what"><span class="name"><span class="group">{group}</span>{job.project.slice(group.length)}</span> <span class="kind">{job.kind}</span></span>
			<span class="text number">
				{#if text.more}<span class="more">{text.more}</span>{/if}
				<span class="main">{text.main}</span>
			</span>
		</summary>
		<dl class="small number">
			{#each facts as [name, value] (name)}<div><dt>{name}</dt><dd>{value}</dd></div>{/each}
		</dl>
	</details>
	{#if confirming}
		<div class="actions" role="group" aria-label="Stop {job.project} {job.kind}?">
			<span class="ask small">Stop it now?</span>
			<!-- A second click at the place of Cancel must not stop the job. -->
			<button class="button danger" id="stop:{job.id}" onclick={() => act('cancel')}>Stop the job</button>
			<button class="button quiet keep" id="keep:{job.id}" onclick={() => confirm(false)} {@attach focus}>Keep it</button>
		</div>
	{:else if buttons.length}
		<div class="actions">
			{#each buttons as action (action)}
				<button
					class={['button', action === 'cancel' ? 'danger' : 'quiet']}
					id="{action}:{job.id}"
					aria-disabled={pending ? 'true' : undefined}
					aria-label="{label(action)} {job.project} {job.kind}"
					onclick={() => press(action)}>{label(action)}</button
				>
			{/each}
		</div>
	{/if}
	{#if note}<p class="note small">{note}</p>{/if}
</li>

<style>
	li {
		container-type: inline-size;
		padding-block: 0;
	}
	summary {
		display: grid;
		grid-template-columns: 1.25rem minmax(0, 1fr) auto 0.5rem;
		align-items: center;
		gap: 0.5rem;
		min-height: 2.75rem;
		border-radius: var(--radius-small);
		list-style: none;
		cursor: pointer;
	}
	summary::-webkit-details-marker {
		display: none;
	}
	/* The arrow of this row stands at its end. */
	summary::before {
		content: none;
	}
	summary::after {
		content: '';
		width: 0.4375rem;
		height: 0.4375rem;
		border: solid var(--control-line);
		border-width: 0 1.5px 1.5px 0;
		rotate: 45deg;
		translate: 0 -0.125rem;
		transition: rotate var(--quick);
	}
	details[open] > summary::after {
		rotate: 225deg;
		translate: 0 0.125rem;
	}
	.mark {
		display: grid;
		place-items: center;
		color: var(--muted);
	}
	.mark :global(.icon) {
		width: 1.125rem;
		height: 1.125rem;
		stroke-width: 2;
	}
	.mark i {
		display: grid;
		place-items: center;
		min-width: 1.25rem;
		height: 1.25rem;
		border: 1px solid var(--control-line);
		border-radius: 0.375rem;
		font: 600 0.75rem/1 system-ui, sans-serif;
		font-variant-numeric: tabular-nums;
	}
	.mark.running i {
		min-width: 0;
		width: 0.625rem;
		height: 0.625rem;
		border: 0;
		border-radius: 50%;
		background: var(--accent);
	}
	.mark:is(.failed, .timeout, .interrupted) {
		color: var(--danger);
	}
	.mark.passed {
		color: var(--accent);
	}
	.what {
		display: flex;
		align-items: baseline;
		gap: 0.375rem;
		min-width: 0;
		white-space: nowrap;
	}
	.what > * {
		overflow: hidden;
		text-overflow: ellipsis;
	}
	/* The project keeps its name as long as it can. The kind gives way first. */
	.what .kind {
		flex: 0 1000 auto;
		min-width: 1.5rem;
		color: var(--muted);
		font-size: 0.875rem;
	}
	.text {
		display: flex;
		align-items: baseline;
		gap: 1rem;
		color: var(--muted);
		font-size: 0.875rem;
	}
	.more {
		display: none;
	}
	.main {
		max-width: 11rem;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	dl {
		display: grid;
		gap: 0.125rem;
		padding: 0 0 0.75rem 1.75rem;
	}
	dl div {
		display: grid;
		grid-template-columns: 5.5rem minmax(0, 1fr);
		gap: 0.5rem;
	}
	dt {
		color: var(--muted);
	}
	.actions {
		display: none;
		align-items: center;
		flex-wrap: wrap;
		gap: 0.25rem;
		padding: 0 0 0.5rem 0.875rem;
	}
	.open .actions {
		display: flex;
	}
	.ask {
		padding-inline: 0.875rem 0.25rem;
		font-weight: 550;
	}
	.button {
		min-height: 2.75rem;
	}
	.keep {
		min-width: 5rem;
	}
	.button[aria-disabled] {
		opacity: 0.6;
		cursor: default;
	}
	.note {
		padding: 0 0 0.75rem 1.75rem;
	}
	@container (width < 20rem) {
		summary {
			grid-template-columns: 1.25rem minmax(0, 1fr) 0.5rem;
			gap: 0 0.5rem;
			padding-block: 0.5rem;
		}
		.text {
			grid-area: 2 / 2;
			min-width: 0;
		}
		.main {
			white-space: normal;
		}
	}
	@media (width < 56rem) {
		.group {
			position: absolute;
			clip-path: inset(50%);
		}
	}
	@media (hover: hover) {
		summary:hover .name {
			text-decoration: underline;
			text-decoration-thickness: 1px;
			text-underline-offset: 0.2em;
		}
	}
	@media (width >= 56rem) {
		li {
			display: grid;
			grid-template-columns: minmax(0, 1fr);
			align-items: start;
			column-gap: 1rem;
		}
		li.controls {
			grid-template-columns: minmax(0, 1fr) 11rem;
		}
		li:has([role='group']) {
			grid-template-columns: minmax(0, 1fr) auto;
		}
		.actions,
		.open .actions {
			display: flex;
			flex-wrap: nowrap;
			justify-content: end;
			padding: 0;
		}
		.more {
			display: inline;
			white-space: nowrap;
		}
		.main {
			min-width: 11rem;
			max-width: 16rem;
			text-align: right;
		}
		.note {
			grid-column: 1 / -1;
		}
	}
</style>
