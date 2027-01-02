<script lang="ts">
	import type { ThreadStage } from './thread.js';

	let { stages, onselect }: { stages: ThreadStage[]; onselect: (id: string) => void } = $props();
</script>

{#if stages.length}
	<section class="thread" aria-label="Goal thread">
		<h3>Goal thread</h3>
		<ol class="strip" role="list">
			{#each stages as stage, i (stage.key)}
				{#if i}<span class="arrow" aria-hidden="true">→</span>{/if}
				<li>
					{#if stage.href}
						<a class="chip" href={stage.href} data-sveltekit-reload>{stage.label} <span class="number muted">{stage.nodes.length}</span></a>
					{:else}
						<button type="button" class="chip" onclick={() => onselect(stage.nodes[0]!.id)}>
							{stage.label} <span class="number muted">{stage.nodes.length}</span>
						</button>
					{/if}
				</li>
			{/each}
		</ol>
	</section>
{/if}

<style>
	.thread {
		display: grid;
		gap: 0.45rem;
		padding-top: 0.85rem;
		margin-top: 0.85rem;
		border-top: 1px solid var(--line);
	}
	h3 {
		margin: 0;
		font-size: 0.78rem;
		text-transform: uppercase;
		letter-spacing: 0.04em;
		color: var(--muted);
	}
	.strip {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.3rem;
		padding: 0;
		margin: 0;
	}
	.strip li {
		display: inline-flex;
	}
	.chip {
		text-decoration: none;
		font-size: 0.82rem;
		padding: 0.25rem 0.6rem;
	}
	.arrow {
		color: var(--muted);
		font-size: 0.8rem;
	}
</style>
