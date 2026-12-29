<script lang="ts">
	import { DONE, FOLLOW_MS, PROBLEMS, send } from '#lib/queue/actions.js';
	import type { Job } from '#lib/queue/model.js';
	import StateIcon from '#lib/queue/StateIcon.svelte';
	import { rowText } from '#lib/queue/view.js';
	import Severity from '#lib/ui/Severity.svelte';
	import { counted, someOf } from '#lib/ui/text.js';
	import type { Need } from './needs.js';

	type Props = { needs: Need[]; /** Of the queue, in seconds. */ now: number; refresh: () => Promise<void> };
	let { needs, now, refresh }: Props = $props();

	const LIMIT = 6;
	const shown = $derived(needs.slice(0, LIMIT));
	const hidden = $derived.by(() => {
		const rest = needs.slice(LIMIT);
		const jobs = rest.filter(({ kind }) => kind === 'job').length;
		return { jobs, security: rest.length - jobs };
	});

	/** One at a time. The buttons of the others wait too. */
	let pending = $state<string>();
	let note = $state('');
	async function retry(job: Job) {
		if (pending) return;
		pending = job.id;
		note = '';
		const problem = await send(job, 'retry');
		note = `${job.project} ${job.kind}: ${problem ? PROBLEMS[problem] : DONE.retry}`;
		await refresh();
		if (!problem) {
			await new Promise((resolve) => setTimeout(resolve, FOLLOW_MS));
			await refresh();
		}
		// The button goes away when the queue does not offer it any more, and takes the focus with it.
		const button = document.activeElement?.id === `retry:${job.id}`;
		pending = undefined;
		if (button) requestAnimationFrame(() => document.activeElement === document.body && document.getElementById(`need:${job.id}`)?.focus({ preventScroll: true }));
	}
</script>

<section class="panel">
	<h2>{counted(needs.length, 'thing')} {needs.length === 1 ? 'needs' : 'need'} you</h2>
	<ul class="rows" role="list">
		{#each shown as need (need.id)}
			<li class="opens">
				{#if need.kind === 'nightly'}
					<span class="mark danger"><StateIcon state="failed" /></span>
					<div>
						<a class="name" href="#nightly">Nightly checks failed</a>
						<p class="facts"><span>{someOf(need.failed)}</span><span>{need.age.state === 'old' ? 'Last report · ' : ''}{need.age.age}</span></p>
					</div>
				{:else if need.kind === 'job'}
					{const { job } = $derived(need)}
					{const text = $derived(rowText(job, now))}
					<span class="mark danger"><StateIcon state={job.state} /></span>
					<div>
						<a class="name" id="need:{job.id}" href="/queue">{job.project} {job.kind}</a>
						<p class="facts"><span>{text.main}{text.more && ` ${text.more}`}</span>{#if job.reason}<span>{job.reason}</span>{/if}</p>
					</div>
					{#if job.actions.includes('retry') || pending === job.id}
						<button type="button" class="button" id="retry:{job.id}" aria-disabled={pending ? 'true' : undefined} onclick={() => retry(job)}
							>{pending === job.id ? 'Adding…' : 'Retry'}<span class="visually-hidden"> {job.project} {job.kind}</span></button
						>
					{/if}
				{:else}
					<span class="mark"><svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3.500 19 6v5.500c0 4.500-3 7.500-7 9-4-1.500-7-4.500-7-9V6Z" /></svg></span>
					{#if need.kind === 'decision'}
						{const { decision } = $derived(need)}
						<div>
							<a class="name" href="/security">{decision.title}</a>
							<p class="facts">
								{#if decision.urgent}<span class="tag danger">Urgent</span>{/if}
								{#if !decision.title.includes(decision.target)}<span>{decision.target}</span>{/if}
								<span>{decision.why}</span>
							</p>
						</div>
					{:else}
						{const { fix } = $derived(need)}
						<div>
							<a class="name" href="/security">Update {fix.package} from {fix.current} to {fix.latest}</a>
							<p class="facts"><Severity of={fix.severity} /><span>{someOf(fix.projects)}</span></p>
						</div>
					{/if}
				{/if}
			</li>
		{/each}
	</ul>
	{#if hidden.security || hidden.jobs}
		<p class="more">
			{#if hidden.security}<a href="/security">{hidden.security} more in Security</a>{/if}
			{#if hidden.jobs}<a href="/queue">{hidden.jobs} more in the queue</a>{/if}
		</p>
	{/if}
	<p class="small" role="status">{note}</p>
</section>

<style>
	section {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 0.5rem;
	}
	/* Without a message, the last row ends with the panel. */
	section > p:empty {
		display: none;
	}
	.rows:not(:has(~ p:not(:empty))) {
		margin-bottom: calc(-1 * var(--inset));
	}
	li {
		display: grid;
		grid-template-columns: 1.25rem minmax(0, 1fr) auto;
		align-items: center;
		gap: 0.75rem;
	}
	.mark {
		align-self: start;
		display: grid;
		padding-top: 0.125rem;
		color: var(--muted);
	}
	.mark.danger {
		color: var(--danger);
	}
	/* Above the link that covers the row. */
	.button {
		position: relative;
		z-index: 1;
		min-height: 2.75rem;
	}
	.button[aria-disabled] {
		opacity: 0.6;
		cursor: default;
	}
	.more {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1.25rem;
	}
	.more a {
		line-height: 2.75rem;
	}
</style>
