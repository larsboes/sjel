<script lang="ts">
	import { formatEur, formatMonth, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import type { FinanceYear } from '#lib/server/overview/finance.js';

	let { year }: { year: FinanceYear } = $props();

	const months = $derived(year.map((m) => ({ ...m, spent: m.rows ? toNumber(m.spending) : null })));
	const known = $derived(months.filter((m) => m.spent !== null));
	const average = $derived(known.length ? known.reduce((sum, m) => sum + m.spent!, 0) / known.length : 0);
	/** Refunds can be higher than what was spent. Such a month has no bar. */
	const top = $derived(Math.max(1, ...known.map((m) => m.spent!)));
	const height = (spent: number) => (Math.max(0, spent) / top) * 100;

	let picked = $state('');
	let hovered = $state('');
	const shown = $derived(months.find((m) => m.month === (hovered || picked)) ?? known.at(-1) ?? months.at(-1));
	const short = (month: string) => formatMonth(month).slice(0, 3);
</script>

{#if known.length > 1 && shown}
	<fieldset>
		<legend class="visually-hidden">Spending by month</legend>
		<div class="readout">
			<p><span class="muted small">Spent in {formatMonth(shown.month).split(' ')[0]}</span><strong class="number">{shown.spent === null ? 'Not in the ledger' : formatEur(shown.spending)}</strong></p>
			<p class="average"><span class="muted small">Monthly average</span><strong class="number">{formatWholeEur(average)}</strong></p>
		</div>
		<div class="plot">
			<svg class="mean" aria-hidden="true"><line x2="100%" y1="{100 - height(average)}%" y2="{100 - height(average)}%" /></svg>
			{#each months as m (m.month)}
				<label class={{ shown: m === shown }} onpointerenter={(event) => { if (event.pointerType === 'mouse') hovered = m.month; }} onpointerleave={() => (hovered = '')}>
					<input type="radio" name="spending-month" value={m.month} bind:group={picked} aria-label="{formatMonth(m.month)}: {m.spent === null ? 'not in the ledger' : formatEur(m.spending)}" />
					<!-- Longer than the plot, so that only the upper corners are round. -->
					<svg aria-hidden="true">{#if m.spent !== null}<rect x="14%" width="72%" y="{100 - height(m.spent)}%" height="120%" rx="4" />{/if}</svg>
					<span>{short(m.month)}</span>
				</label>
			{/each}
		</div>
	</fieldset>
{/if}

<style>
	fieldset {
		display: grid;
		gap: 0.75rem;
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	.readout {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0.5rem 1rem;
	}
	.readout p {
		display: grid;
	}
	.readout strong {
		font-size: 1.25rem;
	}
	.average {
		justify-items: end;
		text-align: end;
	}
	.average span::before {
		content: '';
		display: inline-block;
		width: 0.875rem;
		margin-right: 0.375rem;
		border-top: 1.5px dashed var(--muted);
		vertical-align: middle;
	}
	.plot {
		position: relative;
		display: grid;
		grid-auto-flow: column;
		grid-auto-columns: minmax(0, 1fr);
	}
	svg {
		display: block;
		width: 100%;
		height: 8rem;
		overflow: hidden;
	}
	.mean {
		position: absolute;
		inset: 0 0 auto;
		z-index: 1;
		pointer-events: none;
	}
	line {
		stroke: var(--muted);
		stroke-width: 1.5;
		stroke-dasharray: 6 4;
	}
	label {
		position: relative;
		border-radius: var(--radius-small);
		color: var(--muted);
		font-size: 0.75rem;
		text-align: center;
		cursor: pointer;
	}
	label svg {
		border-bottom: 1px solid var(--line);
	}
	label span {
		display: block;
		padding-block: 0.375rem;
	}
	input {
		position: absolute;
		opacity: 0;
		pointer-events: none;
	}
	label:has(:focus-visible) {
		outline: 2px solid var(--accent);
	}
	rect {
		fill: color-mix(in oklab, var(--accent) 45%, transparent);
		transition: fill var(--quick);
	}
	.shown {
		color: var(--text);
		font-weight: 560;
	}
	.shown rect {
		fill: var(--accent);
	}
	@media (forced-colors: active) {
		rect {
			fill: GrayText;
		}
		.shown rect {
			fill: Highlight;
		}
	}
</style>
