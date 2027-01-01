<script lang="ts">
	import { formatDay, formatEur, toNumber } from '#lib/finance-format.js';
	import type { ValueDay } from '#lib/server/finance/history.js';
	import { rangesOf } from './axis.js';
	import Plot, { type Scale } from './Plot.svelte';

	/** `lead` opens the page with this chart. Otherwise it is one part of the last card. */
	let { history, missing, lead = false }: { history: ValueDay[]; missing: string[]; lead?: boolean } = $props();

	const all = $derived(
		history.map((d) => ({
			day: d.day,
			at: Date.parse(d.day),
			value: toNumber(d.value_eur) ?? 0,
			cost: toNumber(d.cost_eur),
			accounts: d.accounts
		}))
	);
	type Point = (typeof all)[number];
	const last = $derived(all.at(-1));
	const ranges = $derived(rangesOf(all.map((p) => p.day)));
	let shown = $state('All');
	const since = $derived(ranges.find((r) => r.name === shown)?.since ?? '');
	const points = $derived(all.filter((p) => p.day >= since));
	let index = $derived(points.length - 1);
	const picked = $derived(points[index]);
	/** True when a depot joined or left, which moves the line without any change in price. */
	const mixed = $derived(points.some((p) => p.accounts !== points[0]!.accounts));
	const values = $derived(points.flatMap((p) => (p.cost === null ? [p.value] : [p.value, p.cost])));

	/** The line stops where the set of depots changes or a figure is missing. */
	function path({ x, y }: Scale, pick: (p: Point) => number | null) {
		let line = '';
		let before: Point | undefined;
		for (const p of points) {
			const v = pick(p);
			if (v !== null) line += `${before?.accounts === p.accounts ? 'L' : 'M'}${x(p.at).toFixed(1)},${y(v).toFixed(1)}`;
			before = v === null ? undefined : p;
		}
		return line;
	}
</script>

{#snippet body()}
	{#if picked && last}
		<p class="facts number">
			<span class="mark">Value <strong>{formatEur(picked.value)}</strong></span>
			<span class="mark dashed">Paid for it <strong>{picked.cost === null ? 'Unknown' : formatEur(picked.cost)}</strong></span>
			{#if picked.cost !== null}<span>Difference <strong>{formatEur(picked.value - picked.cost, true)}</strong></span>{/if}
			<span>{formatDay(picked.day)}</span>
		</p>
		{#if points.length > 1}
			<Plot bind:index at={points.map((p) => p.at)} low={Math.min(...values)} high={Math.max(...values)} value={picked.value}
				label="Date in the value chart" says={`${formatDay(picked.day)} · ${formatEur(picked.value)}`}>
				{#snippet children(scale)}
					<path d={path(scale, (p) => p.cost)} class="cost" />
					<path d={path(scale, (p) => p.value)} class="value" />
				{/snippet}
			</Plot>
		{/if}
		{#if ranges.length > 1}
			<div>
				<div class="segments" role="group" aria-label="Time range">
					{#each ranges as r (r.name)}
						<label><input type="radio" name="value-range" value={r.name} bind:group={shown} />{r.name}</label>
					{/each}
				</div>
			</div>
		{/if}
		<p class="muted small">
			{#if points.length < 2}The line starts with the next broker day after {formatDay(last.day)}.{/if}
			{#if mixed}The line breaks where a depot was added or removed.{/if}
			{#if missing.length}Not counted: {missing.join(', ')}.{/if}
			Without dividends and sold units. Past values say nothing about the next ones.
		</p>
	{/if}
{/snippet}

{#if last}
	{#if lead}
		<section class="panel block" aria-labelledby="history-title">
			<h2 id="history-title">Portfolio</h2>
			{@render body()}
		</section>
	{:else}
		{@render body()}
	{/if}
{/if}

<style>
	.facts {
		justify-content: flex-start;
		gap: 0.25rem 1.25rem;
	}
	.mark::before {
		content: '';
		display: inline-block;
		width: 0.875rem;
		margin-right: 0.375rem;
		border-top: 2px solid var(--accent);
		vertical-align: middle;
	}
	.dashed::before {
		border-top: 2px dashed var(--muted);
	}
	strong {
		color: var(--text);
	}
	path {
		fill: none;
		stroke-linejoin: round;
		stroke-linecap: round;
	}
	.value {
		stroke: var(--accent);
		stroke-width: 2;
	}
	.cost {
		stroke: var(--muted);
		stroke-width: 1.5;
		stroke-dasharray: 5 4;
	}
</style>
