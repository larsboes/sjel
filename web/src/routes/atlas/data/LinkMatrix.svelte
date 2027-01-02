<script lang="ts">
	import type { KindLinks, KindPair } from '#lib/server/atlas/kind-links.js';
	import { counted } from '#lib/ui/text.js';

	let { data }: { data: KindLinks } = $props();

	type Filter = 'all' | 'connected' | 'gap' | 'inferred';
	let filter = $state<Filter>('all');
	let query = $state('');
	let picked = $state<string>('');
	let hovered = $state<{ row: string; col: string } | null>(null);

	const kindTitle = $derived(new Map(data.kinds.map((k) => [k.id, k.title])));
	const cellMap = $derived(new Map(data.cells.map((c) => [`${c.from}\0${c.to}`, c])));
	const maxLive = $derived(Math.max(1, ...data.cells.map((c) => c.live)));

	const matches = (cell: KindPair | undefined) => {
		if (!cell) return false;
		if (filter === 'all') return true;
		return cell.status === filter;
	};

	const activeKinds = $derived.by(() => {
		const term = query.trim().toLowerCase();
		return data.kinds.filter((k) => {
			if (term && !`${k.title} ${k.id} ${k.group}`.toLowerCase().includes(term)) return false;
			if (filter === 'all') return true;
			return data.cells.some((c) => matches(c) && (c.from === k.id || c.to === k.id));
		});
	});
	const groupBreak = (index: number) => index > 0 && activeKinds[index]!.group !== activeKinds[index - 1]!.group;
	const chosen = $derived.by(() => {
		if (!picked) return null;
		const cell = cellMap.get(picked);
		return cell && matches(cell) ? cell : null;
	});
</script>

<section class="corr" aria-label="Links between kinds">
	<dl class="figures">
		<div><dt>Links</dt><dd class="number">{data.stats.activeLinks}</dd></div>
		<div><dt>Connected pairs</dt><dd class="number">{data.stats.connectedPairs}</dd></div>
		<div><dt>No links yet</dt><dd class="number">{data.stats.gaps}</dd></div>
		<div><dt>Only suggested</dt><dd class="number">{data.stats.inferredOnly}</dd></div>
		<div><dt>Kinds without links</dt><dd class="number">{data.stats.orphanKinds}</dd></div>
	</dl>

	<div class="toolbar">
		<div class="filters" role="group" aria-label="Show pairs">
			{#each ([['all', 'All'], ['connected', 'Connected'], ['gap', 'No links yet'], ['inferred', 'Only suggested']] as const) as [id, label] (id)}
				<button type="button" class={['chip', { active: filter === id }]} aria-pressed={filter === id} onclick={() => (filter = id)}>{label}</button>
			{/each}
		</div>
		<input class="input search" type="search" placeholder="Filter kinds…" aria-label="Filter kinds" bind:value={query} />
		<p class="legend small muted" aria-hidden="true">
			<span><i class="sw connected"></i>Connected</span>
			<span><i class="sw inferred"></i>Only suggested</span>
			<span><i class="sw gap"></i>No links yet</span>
		</p>
	</div>

	<div class="layout">
		<div class="matrix-wrap panel">
			{#if activeKinds.length}
			<table class="matrix">
				<thead>
					<tr>
						<th scope="col" class="corner">From ↓ / To →</th>
						{#each activeKinds as col, ci (col.id)}
							<th scope="col" class={{ hl: hovered?.col === col.id, sep: groupBreak(ci) }}><span>{col.title}</span></th>
						{/each}
					</tr>
				</thead>
				<tbody>
					{#each activeKinds as row, ri (row.id)}
						<tr class={{ sep: groupBreak(ri) }}>
							<th scope="row" class={{ hl: hovered?.row === row.id }}>
								<span>{row.title}</span>
								<small class="muted number">{row.count}</small>
							</th>
							{#each activeKinds as col, ci (col.id)}
								{const key = $derived(`${row.id}\0${col.id}`)}
								{const cell = $derived(cellMap.get(key))}
								{const shown = $derived(matches(cell))}
								{const level = $derived(cell?.live ? Math.max(1, Math.ceil((4 * Math.log1p(cell.live)) / Math.log1p(maxLive))) : 0)}
								<td class={{ hl: hovered?.row === row.id || hovered?.col === col.id, sep: groupBreak(ci) }}>
									{#if cell && shown}
										<button
											type="button"
											class={['cell', cell.status, { chosen: picked === key }]}
											data-level={level}
											aria-label="{row.title} to {col.title}: {cell.live} links, {cell.status === 'gap' ? 'none yet' : cell.status === 'inferred' ? 'only suggested' : 'connected'}"
											onpointerenter={() => (hovered = { row: row.id, col: col.id })}
											onpointerleave={() => (hovered = null)}
											onclick={() => (picked = picked === key ? '' : key)}
										>
											{cell.live || '○'}
										</button>
									{:else}
										<span class="empty" aria-hidden="true"></span>
									{/if}
								</td>
							{/each}
						</tr>
					{/each}
				</tbody>
			</table>
			{:else}
				<p class="muted small empty-msg">Nothing matches this filter. <button type="button" class="link" onclick={() => ((filter = 'all'), (query = ''))}>Show all</button></p>
			{/if}
		</div>

		<aside class="panel detail" aria-label="The chosen pair">
			{#if chosen}
				<h2>{kindTitle.get(chosen.from) ?? chosen.from} → {kindTitle.get(chosen.to) ?? chosen.to}</h2>
				<p class="small muted">
					{chosen.status === 'gap'
						? 'The model allows this link, and no record has one yet.'
						: chosen.status === 'inferred'
							? `${counted(chosen.live, 'suggested link')}. Nobody confirmed one.`
							: `${counted(chosen.live, 'link')}.`}
				</p>
				{#if chosen.relations.length}
					<ul role="list" class="rels">
						{#each chosen.relations as rel (rel.relation)}
							<li>
								<span><strong>{rel.label}</strong> <code class="small">{rel.relation}</code></span>
								<span class="muted small number">{rel.live} · {rel.source}</span>
							</li>
						{/each}
					</ul>
				{/if}
				<p><a class="button small" data-sveltekit-reload href="/explore?scope=all">Open in Explore</a></p>
			{:else}
				<h2>Pick a cell</h2>
				<p class="muted small">
					A filled cell has links. A dashed one is allowed and has none yet. People are left out.
				</p>
			{/if}
		</aside>
	</div>

	{#if data.bridges.length}
		<section class="panel missing">
			<h2>Meet only through another kind</h2>
			<p class="muted small">These kinds have no link of their own. Both have links to the one in the middle.</p>
			<ul role="list">
				{#each data.bridges as opp (`${opp.from}-${opp.to}-${opp.via}`)}
					<li>
						<button
							type="button"
							class="opp-btn"
							onclick={() => {
								filter = 'all';
								hovered = { row: opp.via, col: opp.to };
								const direct = `${opp.via}\0${opp.to}`;
								const reverse = `${opp.to}\0${opp.via}`;
								picked = cellMap.has(direct) ? direct : cellMap.has(reverse) ? reverse : '';
							}}
						>
							<strong>{kindTitle.get(opp.from) ?? opp.from}</strong>
							<span class="muted"> ↔ via {kindTitle.get(opp.via) ?? opp.via} ↔ </span>
							<strong>{kindTitle.get(opp.to) ?? opp.to}</strong>
						</button>
						<span class="muted small number">{opp.strength} links · <a data-sveltekit-reload href="/explore?scope=all">Explore</a></span>
					</li>
				{/each}
			</ul>
		</section>
	{/if}
</section>

<style>
	.corr {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
	}
	.toolbar {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.75rem;
	}
	.filters {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.search {
		width: auto;
		min-width: 11rem;
		flex: 0 1 14rem;
		min-height: 2.25rem;
	}
	.legend {
		display: inline-flex;
		flex-wrap: wrap;
		gap: 0.65rem;
		margin-left: auto;
	}
	.legend span {
		display: inline-flex;
		align-items: center;
		gap: 0.3rem;
	}
	.sw {
		width: 0.7rem;
		height: 0.7rem;
		border-radius: 0.2rem;
	}
	.sw.connected {
		background: color-mix(in oklab, var(--accent) 65%, transparent);
	}
	.sw.inferred {
		border: 1.5px dotted var(--accent);
	}
	.sw.gap {
		border: 1.5px dashed var(--warn);
	}
	.matrix tr.sep th,
	.matrix tr.sep td {
		border-top: 1px solid var(--line);
	}
	.matrix th.sep,
	.matrix td.sep {
		border-left: 1px solid var(--line);
	}
	.empty-msg {
		padding: 1rem 0.5rem;
	}
	.link {
		padding: 0;
		border: 0;
		background: none;
		color: var(--accent);
		cursor: pointer;
	}
	.filters .chip.active {
		background: color-mix(in oklab, var(--accent) 18%, transparent);
		border-color: var(--accent);
	}
	.layout {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
		align-items: start;
	}
	@media (width >= 72rem) {
		.layout {
			grid-template-columns: minmax(0, 1fr) 19rem;
		}
	}
	.matrix-wrap {
		overflow-x: auto;
		padding: 0.75rem;
	}
	.matrix {
		border-collapse: collapse;
		font-size: 0.78rem;
		width: max-content;
		min-width: 100%;
	}
	.matrix th {
		padding: 0.25rem 0.35rem;
		font-weight: 560;
		color: var(--muted);
		text-align: left;
		white-space: nowrap;
	}
	.matrix th.hl {
		color: var(--accent);
	}
	.matrix thead th:not(.corner) {
		writing-mode: vertical-rl;
		transform: rotate(180deg);
		text-align: left;
		vertical-align: bottom;
		padding-bottom: 0.4rem;
		height: 5.5rem;
	}
	.matrix tbody th {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		padding-right: 0.65rem;
	}
	.matrix td {
		padding: 2px;
		text-align: center;
	}
	.matrix td.hl {
		background: var(--fill);
	}
	.cell {
		display: grid;
		place-items: center;
		width: 1.85rem;
		height: 1.85rem;
		margin: 0 auto;
		padding: 0;
		border: 1.5px solid transparent;
		border-radius: 0.45rem;
		font-size: 0.7rem;
		font-variant-numeric: tabular-nums;
		font-weight: 620;
		cursor: pointer;
	}
	/* Four steps, by the number of links. A style attribute would break the content security policy. */
	.cell.connected {
		--strength: 18%;
		background: color-mix(in oklab, var(--accent) var(--strength), transparent);
		color: light-dark(#092226, #f0fbfb);
	}
	.cell[data-level='2'] {
		--strength: 32%;
	}
	.cell[data-level='3'] {
		--strength: 46%;
	}
	.cell[data-level='4'] {
		--strength: 60%;
	}
	.cell.inferred {
		background: var(--fill);
		border-style: dotted;
		border-color: var(--accent);
		color: var(--accent);
	}
	.cell.gap {
		background: none;
		border-style: dashed;
		border-color: var(--warn);
		color: var(--warn);
	}
	.cell.chosen {
		outline: 2px solid var(--text);
		outline-offset: 1px;
	}
	.empty {
		display: block;
		width: 1.85rem;
		height: 1.85rem;
	}
	.detail {
		display: grid;
		gap: 0.65rem;
	}
	.rels li,
	.missing li {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.35rem 0.75rem;
		padding-block: 0.375rem;
		border-top: 1px solid var(--line);
	}
	.missing {
		display: grid;
		gap: 0.5rem;
	}
	.opp-btn {
		padding: 0;
		border: 0;
		background: none;
		color: var(--text);
		text-align: left;
		cursor: pointer;
	}
	.opp-btn:hover strong {
		color: var(--accent);
	}
</style>
