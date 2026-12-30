<script lang="ts">
	import Severity from '#lib/ui/Severity.svelte';
	import { counted, someOf } from '#lib/ui/text.js';
	import type { Need } from './needs.js';

	let { needs }: { needs: Need[] } = $props();

	const LIMIT = 6;
	const shown = $derived(needs.slice(0, LIMIT));
	const hidden = $derived(needs.length - shown.length);
</script>

<section class="panel">
	<h2>{counted(needs.length, 'thing')} {needs.length === 1 ? 'needs' : 'need'} you</h2>
	<ul class="rows" role="list">
		{#each shown as need (need.id)}
			<li class="opens">
				{#if need.kind === 'nightly'}
					<span class="mark danger"><svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4 21 19.500H3ZM12 10v4M12 16.800v.01" /></svg></span>
					<div>
						<a class="name" href="#nightly">Nightly checks failed</a>
						<p class="facts"><span>{someOf(need.failed)}</span><span>{need.age.state === 'old' ? 'Last report · ' : ''}{need.age.age}</span></p>
					</div>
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
	{#if hidden}<p><a class="more" href="/security">{hidden} more in Security</a></p>{/if}
</section>

<style>
	section {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 0.5rem;
	}
	.rows:last-child {
		margin-bottom: calc(-1 * var(--inset));
	}
	li {
		display: grid;
		grid-template-columns: 1.25rem minmax(0, 1fr);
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
	.more {
		line-height: 2.75rem;
	}
</style>
