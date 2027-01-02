<script lang="ts">
	import { formatDay, formatMonth } from '#lib/finance-format.js';
	import type { FinanceThemes } from '#lib/server/overview/finance.js';
	import { around, blend, changes, figures, inFall, known, levels, monthEnd } from './mix.js';
	import MixChart, { type Line } from './MixChart.svelte';
	import { change, instead } from './percent.js';

	/** What a part of a theme beside world shares did in the past. The theme comes from here or from an idea. */
	let { report, theme = $bindable(), share = $bindable(10) }: {
		report: FinanceThemes;
		theme: string;
		/** The part of the theme, from 0 to 50 %. */
		share?: number;
	} = $props();
	/** A second theme with the same share. Empty for none. */
	let compared = $state('');
	/** The first day of the past fall that fills the chart. Empty for the whole time. */
	let chosen = $state('');

	const ROWS = $derived([
		['year', 'A year', `over ${report.years} years`],
		['swing', 'Yearly swing', 'up and down'],
		['worst', 'Deepest fall', 'between month ends']
	] as const);
	const base = $derived(report.base);
	const first = $derived(report.first_month);
	const picked = $derived(report.themes.find((t) => t.key === theme) ?? report.themes[0]);
	const other = $derived(report.themes.find((t) => t.key === compared && t !== picked));
	const both = $derived([picked, other].filter((t) => t !== undefined));
	const names = $derived(other ? both.map((t) => `${share}% ${t.name}`) : [`With ${share}%`]);
	/** All months in which each of them has a price. */
	const all = $derived(both.length ? known(...both.map((t) => t.returns)) : null);

	const falls = $derived(
		report.crashes.map((crash, i) => {
			const own = both.map((t) => t.crashes[i] ?? null);
			return { ...crash, world: base?.crashes[i], own, span: first && all && !own.includes(null) ? around(first, crash, all) : null };
		})
	);
	const fall = $derived(falls.find((f) => f.from === chosen && f.span));
	const bands = $derived(report.crashes.map((c) => ({ from: Date.parse(c.from), to: Date.parse(c.to) })));

	/** The stretch of time in the chart. Nothing here depends on the share, so the slider moves only the mixes. */
	const shown = $derived.by(() => {
		const span = fall?.span ?? all;
		if (!base || !first || !span) return null;
		const world = changes(base.returns, span);
		const own = both.map((t) => changes(t.returns, span));
		return { world, own, at: Array.from({ length: world.length + 1 }, (_, i) => monthEnd(first, span.from + i)), fixed: [levels(world), levels(own[0]!)] as const };
	});
	const lines = $derived.by((): Line[] => {
		if (!shown || !base || !picked) return [];
		const mixes = shown.own.map((own) => levels(blend(shown.world, own, share)));
		return [
			{ kind: 'world', name: base.name, values: shown.fixed[0] },
			{ kind: 'theme', name: picked.name, values: shown.fixed[1] },
			...mixes.map((values, i) => ({ kind: i ? ('other' as const) : ('mix' as const), name: names[i]!, values }))
		];
	});

	/** The time of the yearly figures. Without a price in all of it, only the time since the start is left. */
	const measured = $derived.by(() => {
		if (!base || !all) return null;
		const end = base.returns.length;
		const from = end - report.years * 12;
		const full = from >= 0 && all.from <= from && all.to === end;
		const span = full ? { from, to: end } : all;
		const world = changes(base.returns, span);
		const own = both.map((t) => changes(t.returns, span));
		const before = figures(world);
		return before && { full, span, world, own, before, alone: figures(own[0]!) };
	});
	const results = $derived(measured ? measured.own.map((own) => figures(blend(measured.world, own, share))!) : []);
	const since = $derived(measured && first ? formatMonth(new Date(monthEnd(first, measured.span.from)).toISOString()) : '');
</script>

{#if base && picked}
	<section class="panel block" aria-labelledby="mix-title">
		<h2 id="mix-title" tabindex="-1">Try a mix</h2>
		<div class="controls">
			<div class="field">
				<label for="mix-theme">Beside {base.name.toLowerCase()}</label>
				<select id="mix-theme" class="input" bind:value={() => picked.key, (key) => (theme = key)}>
					{#each report.themes as t (t.key)}<option value={t.key}>{t.name}</option>{/each}
				</select>
			</div>
			{#if report.themes.length > 1}
				<div class="field">
					<label for="mix-other">Compare with</label>
					<select id="mix-other" class="input" bind:value={() => other?.key ?? '', (key) => (compared = key)}>
						<option value="">Nothing</option>
						{#each report.themes.filter((t) => t !== picked) as t (t.key)}<option value={t.key}>{t.name}</option>{/each}
					</select>
				</div>
			{/if}
			<div class="field wide">
				<label for="mix-share">Share</label>
				<div class="slide">
					<input id="mix-share" type="range" min="0" max="50" step="5" bind:value={share} aria-valuetext="{share}%" />
					<output class="number" for="mix-share">{share}%</output>
				</div>
			</div>
		</div>
		{#if measured}
			<div class="number">
				{#each results as result, i (i)}
					<p class="result">
						{#if other}<strong>{names[i]}:</strong>{/if}
						<span>Deepest fall {instead(result.worst, measured.before.worst)}.</span>
						<!-- A figure a year from a few months would say more than they do. -->
						{#if measured.world.length >= 12}<span>A year {instead(result.year, measured.before.year)}.</span>{/if}
					</p>
				{/each}
				<p class="muted small">{measured.full ? `Over ${report.years} years` : `Since ${since}`}</p>
			</div>
		{/if}
		<div class="parts">
			{#if shown}
				<div class="part"><MixChart at={shown.at} {lines} falls={bands} low={fall ? Date.parse(fall.to) : null} /></div>
			{/if}
			<!-- svelte-ignore a11y_no_noninteractive_tabindex (with the largest text the table scrolls, also with the arrow keys) -->
			<div class="part scroll" role="region" aria-label="Past falls" tabindex="0">
				<table class={['number', { compares: other }]}>
					<caption class="visually-hidden">World shares, {both.map((t) => t.name).join(', ')} and {share}% of it beside world shares, in past falls</caption>
					<thead>
						<tr>
							<th scope="col">World shares fell</th><th scope="col">World</th><th scope="col" class="alone">{other ? picked.name : 'Theme'}</th>
							{#each names as name, i (i)}<th scope="col">{name}</th>{/each}
						</tr>
					</thead>
					<tbody>
						{#each falls as f (f.from)}
							<tr>
								<th scope="row">
									{#if f.span}
										<button type="button" class="chip" aria-pressed={f === fall} onclick={() => (chosen = f === fall ? '' : f.from)}>{f.name}</button>
									{:else}{f.name}{/if}
								</th>
								<td>{change(f.world)}</td>
								<td class="alone">{change(f.own[0])}</td>
								{#each f.own as own, i (i)}<td><strong>{change(inFall(f.world, own, share))}</strong></td>{/each}
							</tr>
						{/each}
					</tbody>
					{#if measured?.full}<tbody>
						{#each ROWS as [key, name, note] (key)}
							<tr>
								<th scope="row">{name} <span class="muted">{note}</span></th>
								<td>{change(measured.before[key])}</td>
								<td class="alone">{change(measured.alone?.[key])}</td>
								{#each results as result, i (i)}<td><strong>{change(result[key])}</strong></td>{/each}
							</tr>
						{/each}
					</tbody>{/if}
				</table>
			</div>
		</div>
		<p class="muted small">
			{#each both as t (t.key)}
				{const late = $derived(first !== null && (known(t.returns)?.from ?? Infinity) > Math.max(0, base.returns.length - report.years * 12))}
				{#if other}{t.name}:{/if}
				{t.stand_in}, in euros.
				{#if late || t.crashes.includes(null)}Its prices start {formatDay(t.since)}{late ? `, too late for figures over ${report.years} years` : ''}.{/if}{' '}
			{/each}
			The chart sets a mix back to {share}% each month, the past falls do not.
			Your own holdings are not in it. {report.model} Prices through {formatDay(report.as_of)}.
		</p>
	</section>
{/if}

<style>
	h2 {
		scroll-margin-top: 1rem;
	}
	h2:focus {
		outline: none;
	}
	.controls {
		display: flex;
		flex-wrap: wrap;
		align-items: end;
		gap: 0.75rem 1rem;
	}
	/* On a phone each list has its own line, so that the name of a theme fits. */
	.controls > .field {
		flex: 1 1 min(11rem, 100%);
		max-width: 20rem;
	}
	.controls > .wide {
		flex-basis: min(18rem, 100%);
		max-width: 28rem;
	}
	.slide {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: max(var(--target), 2.5rem);
	}
	.slide input {
		flex: 1;
		min-width: 0;
		height: var(--target);
		margin: 0;
		accent-color: var(--accent);
		cursor: pointer;
		/* Up and down still scrolls the page. */
		touch-action: pan-y;
	}
	output {
		min-width: 3ch;
		font-weight: 600;
		text-align: end;
	}
	/* Each sentence stays in one piece where it fits. */
	.result > * {
		display: inline-block;
		margin-inline-end: 0.25rem;
	}
	.parts {
		display: flex;
		flex-wrap: wrap;
		align-items: start;
		gap: 1rem 2rem;
		margin-top: 0.5rem;
	}
	.part {
		flex: 1 1 min(22rem, 100%);
		min-width: 0;
	}
	.scroll {
		overflow-x: auto;
		container-type: inline-size;
		/* Room for the focus ring of a button at the edge. */
		margin-inline: -0.25rem;
		padding-inline: 0.25rem;
	}
	table {
		width: 100%;
		border-collapse: collapse;
		font-size: 0.9375rem;
	}
	th,
	td {
		padding: 0.5rem 0;
		border-top: 1px solid var(--line);
		text-align: end;
		vertical-align: baseline;
		font-weight: 500;
	}
	td {
		font-weight: 400;
		white-space: nowrap;
	}
	/* The button brings its own height. */
	th:has(.chip) {
		padding-block: 0.125rem;
	}
	.chip {
		min-height: var(--target);
	}
	.chip[aria-pressed='true'] {
		background: var(--accent);
		color: var(--on-accent);
	}
	thead th {
		border: 0;
		color: var(--muted);
		font-size: 0.8125rem;
	}
	:is(th, td) + :is(th, td) {
		padding-inline-start: 0.625rem;
	}
	th:first-child {
		text-align: start;
	}
	tbody + tbody tr:first-child > * {
		border-top: 2px solid var(--line);
	}
	th .muted {
		display: block;
		font-size: 0.8125rem;
		font-weight: 400;
	}
	/* The second mix takes the place of the theme alone, which the chart still shows. */
	@container (width < 30em) {
		.compares .alone {
			display: none;
		}
		.compares :is(th, td) + :is(th, td) {
			padding-inline-start: 0.25rem;
		}
	}
	/* On the smallest phone the mix counts more than the theme alone. */
	@container (width < 17.5em) {
		.alone {
			display: none;
		}
	}
</style>
