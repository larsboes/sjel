<script lang="ts">
	import type { ImpactResult } from './impact.js';

	let {
		result,
		active,
		hops = $bindable(),
		ontoggle,
		onselect
	}: {
		result: ImpactResult;
		active: boolean;
		hops: number;
		ontoggle: (next: boolean) => void;
		onselect: (id: string) => void;
	} = $props();

	const FIRST = 6;
	let expanded = $state(false);
	$effect.pre(() => {
		void result.root;
		expanded = false;
	});
</script>

{#if result.items.length}
	<section class="impact" aria-label="What this affects">
		<div class="head">
			<h3>What this affects <span class="number muted">{result.items.length}</span></h3>
			<button type="button" class="button quiet" aria-pressed={active} onclick={() => ontoggle(!active)}>
				{active ? 'Clear highlight' : 'Highlight'}
			</button>
		</div>
		{#if active}
			<div class="hops" role="group" aria-label="Depth">
				<span class="small muted">Links away</span>
				{#each [1, 2, 3, 4, 5] as level (level)}
					<button type="button" class="chip" aria-pressed={hops === level} onclick={() => (hops = level)}>
						{level}<span class="visually-hidden"> {level === 1 ? 'hop' : 'hops'}</span>
					</button>
				{/each}
				{#if result.urgentCount}<span class="tag danger">{result.urgentCount} urgent</span>{/if}
			</div>
			{#each result.layers as { layer, items } (layer)}
				<div class="layer">
					<p class="small muted">{layer} · {items.length}</p>
					<ul role="list">
						{#each expanded ? items : items.slice(0, FIRST) as item (item.id)}
							<li>
								<button type="button" class="row" onclick={() => onselect(item.id)}>
									<span><strong>{item.node.label}</strong><small>{item.via} · {item.hop} {item.hop === 1 ? 'hop' : 'hops'}</small></span>
									{#if item.node.urgent}<span class="tag danger">Urgent</span>{/if}
									<span aria-hidden="true">›</span>
								</button>
							</li>
						{/each}
					</ul>
				</div>
			{/each}
			{#if result.layers.some((l) => l.items.length > FIRST)}
				<button type="button" class="button quiet" onclick={() => (expanded = !expanded)}>
					{expanded ? 'Show fewer' : 'Show all'}
				</button>
			{/if}
		{:else}
			<p class="small muted">
				{result.layers.map((l) => `${l.items.length} ${l.layer.toLowerCase()}`).join(' · ')}
			</p>
		{/if}
	</section>
{/if}

<style>
	.impact {
		display: grid;
		gap: 0.45rem;
		padding-top: 0.85rem;
		margin-top: 0.85rem;
		border-top: 1px solid var(--line);
	}
	.head,
	.hops {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
	}
	.head {
		justify-content: space-between;
	}
	.hops .chip {
		padding: 0 0.65rem;
		font-size: 0.8125rem;
	}
	.hops [aria-pressed='true'] {
		background: var(--accent);
		color: var(--on-accent);
	}
	h3 {
		margin: 0;
		font-size: 0.78rem;
		text-transform: uppercase;
		letter-spacing: 0.04em;
		color: var(--muted);
	}
	.layer {
		display: grid;
		gap: 0.2rem;
	}
	.row {
		width: 100%;
		display: flex;
		flex-wrap: nowrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		min-height: 2.25rem;
		padding: 0.4rem 0.6rem;
		border: 0;
		border-radius: 0.65rem;
		background: var(--fill);
		color: var(--text);
		text-align: left;
		cursor: pointer;
	}
	.row span:first-child {
		flex: 1;
		min-width: 0;
		display: grid;
	}
	.row strong,
	.row small {
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.row small {
		color: var(--muted);
		font-size: 0.78rem;
	}
</style>
