<script lang="ts">
	import { formatDay } from '#lib/finance-format.js';
	import type { FinanceThemes } from '#lib/server/overview/finance.js';
	import { change } from './percent.js';

	/** What a part of a theme beside world shares did in past falls. The choice comes from here or from an idea. */
	let { report, theme = $bindable() }: { report: FinanceThemes; theme: string } = $props();
	let share = $state(10);
	const picked = $derived(report.themes.find((t) => t.key === theme) ?? report.themes[0]);
	const mix = $derived(picked?.mixes.find((m) => m.share_pct === share));
	const FIGURES = $derived([
		['year_pct', 'A year', `over ${report.years} years`],
		['swing_pct', 'Yearly swing', 'up and down'],
		['worst_pct', 'Deepest fall', 'between month ends']
	] as const);
	const young = $derived(picked?.crashes.includes(null));
</script>

{#if report.base && picked && mix}
	<section class="panel block" aria-labelledby="mix-title">
		<h2 id="mix-title" tabindex="-1">Try a mix</h2>
		<div class="controls">
			<div class="field">
				<label for="mix-theme">Beside {report.base.name.toLowerCase()}</label>
				<select id="mix-theme" class="input" bind:value={() => picked.key, (key) => (theme = key)}>
					{#each report.themes as t (t.key)}<option value={t.key}>{t.name}</option>{/each}
				</select>
			</div>
			<fieldset>
				<legend class="visually-hidden">Share of the theme</legend>
				<div class="segments">
					{#each picked.mixes as m (m.share_pct)}
						<label><input type="radio" name="share" value={m.share_pct} bind:group={share} />{m.share_pct}%</label>
					{/each}
				</div>
			</fieldset>
		</div>
		<!-- svelte-ignore a11y_no_noninteractive_tabindex (with the largest text the table scrolls, also with the arrow keys) -->
		<div class="scroll" role="region" aria-labelledby="mix-title" tabindex="0">
		<table class="number">
			<caption class="visually-hidden">World shares, {picked.name} and {share}% of it beside world shares, in past falls</caption>
			<thead>
				<tr><th scope="col">World shares fell</th><th scope="col">World</th><th scope="col">Theme</th><th scope="col">With {share}%</th></tr>
			</thead>
			<tbody>
				{#each report.crashes as crash, i (crash.from)}
					<tr>
						<th scope="row">{crash.name}</th>
						<td>{change(report.base.crashes[i])}</td>
						<td>{change(picked.crashes[i])}</td>
						<td><strong>{change(mix.crashes[i])}</strong></td>
					</tr>
				{/each}
			</tbody>
			{#if mix.year_pct !== null}<tbody>
				{#each FIGURES as [key, name, note] (key)}
					<tr>
						<th scope="row">{name} <span class="muted">{note}</span></th>
						<td>{change(report.base[key])}</td>
						<td>{change(picked[key])}</td>
						<td><strong>{change(mix[key])}</strong></td>
					</tr>
				{/each}
			</tbody>{/if}
		</table>
		</div>
		<p class="muted small">
			{picked.stand_in}, in euros.
			{#if young || mix.year_pct === null}Its prices start {formatDay(picked.since)}{mix.year_pct === null ? `, too late for figures over ${report.years} years` : ''}.{/if}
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
	.field {
		flex: 0 1 18rem;
	}
	fieldset {
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	.scroll {
		max-width: 100%;
		overflow-x: auto;
	}
	table {
		width: 100%;
		max-width: 44rem;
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
</style>
