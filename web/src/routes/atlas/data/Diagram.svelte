<script lang="ts">
	// The tables or the kinds in columns. The lines only repeat what the text beside them says, so a phone and a screen reader do without.
	import type { Snippet } from 'svelte';
	import type { Chart } from '#lib/atlas/data.js';

	let { chart, at, near, href, unit = ['', ''], head, more }: {
		chart: Chart;
		at: string | null;
		near: ReadonlySet<string> | null;
		/** The address that selects a box, or that selects nothing. */
		href: (id: string | null) => string;
		/** What a number counts, for a screen reader. */
		unit?: [one: string, many: string];
		/** Stands beside the title of a column. */
		head?: Snippet<[group: string]>;
		/** Stands below the name in a box. */
		more?: Snippet<[id: string]>;
	} = $props();

	type Line = { d: string; solid: boolean; lit: boolean };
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
		chart.links.flatMap((l): Line[] => {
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
			return [{ d, solid: l.solid, lit }];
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
		{#each lines as line, i (i)}
			<path class={['line', { lit: line.lit, dim: at && !line.lit, loose: !line.solid }]} d={line.d} marker-end="url(#data-end)" />
		{/each}
	</svg>
	{#each chart.groups as group (group)}
		<section>
			<h2>{group}{@render head?.(group)}</h2>
			<ul role="list" data-sveltekit-reset="false">
				{#each chart.boxes.filter((t) => t.group === group) as t (t.id)}
					<li>
						<a
							class={['table', { strong: t.id === at, dim: at && t.id !== at && !near?.has(t.id) }]}
							href={href(t.id === at ? null : t.id)}
							aria-current={t.id === at ? 'true' : undefined}
							data-table={t.id}
						>
							<span class="name">{t.title}{@render more?.(t.id)}</span>
							{#if t.count !== undefined}
								<span class="muted small number">{t.count}<span class="visually-hidden"> {unit[t.count === 1 ? 0 : 1]}</span></span>
							{/if}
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
		/* The lines behind it do not run through the name. */
		background: linear-gradient(var(--card), var(--card)), var(--bg);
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
		background: linear-gradient(var(--accent-soft), var(--accent-soft)), var(--bg);
	}
	.table.dim {
		color: var(--muted);
		box-shadow: var(--edge);
	}
	.line {
		fill: none;
		stroke: var(--control-line);
		stroke-width: 1.25;
		opacity: 0.7;
	}
	.loose {
		stroke-dasharray: 4 4;
	}
	.line.lit {
		stroke: var(--accent);
		stroke-width: 2;
		opacity: 1;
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
			grid-auto-flow: column;
			grid-auto-columns: minmax(0, 1fr);
			grid-template-columns: none;
			gap: 1.75rem;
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
