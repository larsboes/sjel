<script lang="ts">
	import { formatPct, formatWholeEur } from '#lib/finance-format.js';
	import type { FinanceSales } from '#lib/server/overview/finance.js';

	let { report }: { report: FinanceSales } = $props();
	let chosen = $state(0);
	const position = $derived(report.positions[chosen] ?? report.positions[0]);
	const steps = $derived(position?.steps ?? []);
	const FIGURES = [
		['proceeds_eur', 'Value sold'],
		['gain_eur', 'Gain in it'],
		['tax_eur', 'Tax'],
		['after_tax_eur', 'After tax'],
		['order_left_eur', 'Exemption order left']
	] as const;
</script>

<details class="panel sale">
	<summary><strong>What a sale would mean</strong> <span class="muted small">Tax and mix for each position of your sale plan</span></summary>
	<div class="block">
		{#if report.problem}
			<p>Cannot say. {report.problem}</p>
		{:else if !position}
			<p>Your sale plan has no positions.</p>
		{:else}
			<div class="field">
				<label for="sale-position">Position</label>
				<select id="sale-position" class="input" bind:value={chosen}>
					{#each report.positions as p, i (i)}<option value={i}>{p.name}</option>{/each}
				</select>
			</div>
			{#if position.problem}
				<p>Cannot say. {position.problem}</p>
			{:else}
				<table class="number">
					<caption class="visually-hidden">Estimate for selling a part of {position.name}</caption>
					<thead>
						<tr>
							<th scope="col"><span class="tag">Estimate</span></th>
							{#each steps as step (step.share_pct)}<th scope="col">{step.share_pct}%</th>{/each}
						</tr>
					</thead>
					<tbody>
						{#each FIGURES as [key, label] (key)}
							<tr>
								<th scope="row">{label}</th>
								{#each steps as step (step.share_pct)}<td>{formatWholeEur(step[key])}</td>{/each}
							</tr>
						{/each}
						{#each steps[0]?.mix ?? [] as row, i (row.name)}
							<tr>
								<th scope="row"><span class="class">{row.name}</span> <span class="muted">now {formatPct(row.actual_pct)}{row.target_pct === null ? '' : `, target ${formatPct(row.target_pct)}`}</span></th>
								{#each steps as step (step.share_pct)}<td>{formatPct(step.mix[i]?.after_pct)}</td>{/each}
							</tr>
						{/each}
					</tbody>
				</table>
				<p class="muted small">{report.model} {position.notes.join(' ')}</p>
			{/if}
		{/if}
	</div>
</details>

<style>
	summary {
		cursor: pointer;
	}
	.block {
		padding-top: 0.75rem;
	}
	.field {
		max-width: 24rem;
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
	}
	thead :is(th, td) {
		border: 0;
	}
	:is(th, td) + :is(th, td) {
		padding-inline-start: 0.625rem;
	}
	th {
		font-weight: 500;
	}
	th:first-child {
		text-align: start;
	}
	th .muted {
		display: block;
		font-size: 0.8125rem;
		font-weight: 400;
	}
	.class {
		display: inline-block;
	}
	.class::first-letter {
		text-transform: uppercase;
	}
</style>
