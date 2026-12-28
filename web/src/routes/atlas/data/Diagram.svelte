<script lang="ts">
	// The tables in columns. The lines only repeat what the text beside them says, so a phone and a screen reader do without.
	import type { DataModel } from '#lib/atlas/data.js';

	let { model, at, near }: { model: DataModel; at: string | null; near: ReadonlySet<string> | null } = $props();

	type Line = { id: string; d: string; enforced: boolean; lit: boolean };
	type Box = { left: number; right: number; y: number; column: number };

	let width = $state(0);
	let height = $state(0);
	let root = $state<HTMLElement>();
	let boxes = $state.raw(new Map<string, Box>());

	// The places of the boxes follow from the width and the text, so they are read again when the size changes.
	$effect(() => {
		if (!root || !width || !height) return;
		const from = root.getBoundingClientRect();
		const found = new Map<string, Box>();
		root.querySelectorAll<HTMLElement>('[data-table]').forEach((box) => {
			const r = box.getBoundingClientRect();
			found.set(box.dataset.table!, { left: r.left - from.left, right: r.right - from.left, y: r.top + r.height / 2 - from.top, column: Math.round(r.left) });
		});
		boxes = found;
	});

	const lines = $derived(
		model.links.flatMap((l): Line[] => {
			const [a, b] = [boxes.get(l.from), boxes.get(l.to)];
			if (!a || !b || a === b) return [];
			const lit = l.from === at || l.to === at;
			let d: string;
			if (a.column === b.column) {
				const out = Math.max(6, Math.min(22, Math.abs(a.y - b.y) / 5));
				d = `M${a.left} ${a.y}C${a.left - out} ${a.y} ${b.left - out} ${b.y} ${b.left} ${b.y}`;
			} else {
				const [x, to] = a.left < b.left ? [a.right, b.left] : [a.left, b.right];
				const middle = (x + to) / 2;
				d = `M${x} ${a.y}C${middle} ${a.y} ${middle} ${b.y} ${to} ${b.y}`;
			}
			return [{ id: `${l.from} ${l.to} ${l.via}`, d, enforced: l.enforced, lit }];
		})
	);
</script>

<div class="diagram" bind:this={root} bind:clientWidth={width} bind:clientHeight={height}>
	<svg aria-hidden="true" {width} {height}>
		<defs>
			<marker id="data-end" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="7" markerHeight="7" orient="auto">
				<path d="M1 1 7 4 1 7" fill="none" stroke="context-stroke" stroke-width="1.4" />
			</marker>
		</defs>
		{#each lines as line (line.id)}
			<path class={['line', { lit: line.lit, dim: at && !line.lit, loose: !line.enforced }]} d={line.d} marker-end="url(#data-end)" />
		{/each}
	</svg>
	{#each model.groups as group (group)}
		<section>
			<h2>{group}</h2>
			<ul role="list" data-sveltekit-reset="false">
				{#each model.tables.filter((t) => t.group === group) as t (t.id)}
					<li>
						<a
							class={['table', { strong: t.id === at, dim: at && t.id !== at && !near?.has(t.id) }]}
							href={t.id === at ? '/atlas/data' : `/atlas/data?at=${t.id}`}
							aria-current={t.id === at ? 'true' : undefined}
							data-table={t.id}
						>
							<span class="name">{t.title}</span>
							<span class="muted small number">{t.rows}<span class="visually-hidden">{t.rows === 1 ? ' row' : ' rows'}</span></span>
						</a>
					</li>
				{/each}
			</ul>
		</section>
	{/each}
</div>

<style>
	.diagram {
		position: relative;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
		min-width: 0;
	}
	svg {
		display: none;
	}
	h2 {
		margin-bottom: 0.5rem;
		font-size: 0.875rem;
		color: var(--muted);
	}
	ul {
		display: grid;
		gap: 0.5rem;
	}
	/* Above the lines. */
	section {
		position: relative;
	}
	.table {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		min-height: 2.75rem;
		padding: 0.375rem 0.75rem;
		border: 1px solid transparent;
		border-radius: var(--radius-small);
		background: var(--surface);
		box-shadow: var(--raise);
		color: var(--text);
		font-size: 0.9375rem;
		line-height: 1.25;
		text-decoration: none;
	}
	.table:hover {
		border-color: var(--accent);
	}
	.name {
		min-width: 0;
		font-weight: 550;
	}
	.strong {
		border-color: var(--accent);
		background: var(--accent-soft);
	}
	.table.dim {
		color: var(--muted);
		box-shadow: var(--edge);
	}
	.line {
		fill: none;
		stroke: var(--control-line);
		stroke-width: 1.25;
	}
	.loose {
		stroke-dasharray: 4 4;
	}
	.line.lit {
		stroke: var(--accent);
		stroke-width: 2;
	}
	.line.dim {
		opacity: 0.25;
	}
	@media (width >= 56rem) {
		svg {
			position: absolute;
			inset: 0;
			display: block;
			overflow: visible;
			pointer-events: none;
		}
		.diagram {
			grid-template-columns: repeat(4, minmax(0, 1fr));
			gap: 3rem;
			padding-left: 1.5rem;
		}
		ul {
			gap: 1.25rem;
		}
	}
	@media (forced-colors: active) {
		.strong {
			outline: 2px solid Highlight;
		}
	}
</style>
