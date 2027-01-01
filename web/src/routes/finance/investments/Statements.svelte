<script lang="ts">
	import { formatDay, formatEur } from '#lib/finance-format.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';

	let { review, statements, inspect }: {
		review: BrokerReturns['reconciliation'];
		statements: BrokerReturns['statements'];
		/** Opens a day in the chart. */
		inspect: (day: string) => void;
	} = $props();
	let year = $state('');
	let day = $state('');
	let showMatched = $state(false);
	const years = $derived([...new Set(review?.changes.map((p) => p.day.slice(0, 4)))].toReversed());
	const changes = $derived(review?.changes.filter((p) => p.day.startsWith(year)).toReversed() ?? []);
	const matched = $derived(changes.filter((p) => !p.remaining && !p.interest));
	const euro = (value: number, signed = false) => formatEur(value / 100, signed);
	function show(chosen: string) {
		day = chosen;
		inspect(chosen);
	}
</script>

{#if review}
	<p class="small muted">All years through {formatDay(review.through)}</p>
	<dl class="funding">
		<div><dt>Posted funding</dt><dd>{euro(review.posted)}</dd></div>
		<div><dt>Implied funding</dt><dd>{euro(review.implied)}</dd></div>
		<div><dt>Difference</dt><dd>{euro(review.posted - review.implied, true)}</dd></div>
	</dl>
	<p class="small muted">Scalable’s valuation minus its absolute return gives implied funding. Each row shows a change in the difference. These explanations leave cash flows and plan results unchanged.</p>
	<div class="controls">
		{#if years.length > 1}
			<label>Changes in
				<select class="input" bind:value={year}>
					<option value="">all years</option>
					{#each years as y (y)}<option value={y}>{y}</option>{/each}
				</select>
			</label>
		{/if}
		<strong>{changes.length} {changes.length === 1 ? 'change' : 'changes'}</strong>
		{#if matched.length}
			<label><input type="checkbox" bind:checked={showMatched} /> Include matches</label>
		{/if}
	</div>
	{#each changes.filter((p) => showMatched || p.interest || p.remaining) as row (row.day)}
		<div class="change">
			<div class="controls">
				<button type="button" class="button quiet" aria-pressed={day === row.day}
					onclick={() => show(row.day)}>View {formatDay(row.day)} on chart</button>
				<strong>{euro(row.change, true)}</strong>
			</div>
			{#if row.taxes || row.refunds}
				<p class="small">Reported taxes {euro(row.taxes)} · Refunds {euro(row.refunds)}</p>
			{/if}
			{#if row.interest}
				<p class="small">Estimated interest deduction {euro(row.interest)} from value dates and nearby statements. The original amount is unverified.</p>
			{/if}
			{#if row.remaining}
				<p class="small">{row.reviewed ? 'Unexplained' : 'Needs review'} · {euro(row.remaining, true)}.
					{#if row.transfer}Securities moved between accounts. Check how Scalable calculated the return across the transfer.{/if}</p>
			{/if}
			<p class="small muted">Difference to date {euro(row.gap, true)}</p>
		</div>
	{:else}
		<p class="small">{changes.length ? 'All changes match reported taxes and refunds.' : 'No changes in this period.'}</p>
	{/each}
	<p class="small muted">{review.reviewed ? 'Funding review dated ' + formatDay(review.reviewed) + '.' : 'No matching funding review.'} Downloading a PDF does not verify its amounts.</p>
{/if}
{#if statements}
	<p class="small">{statements.count} PDFs in the private archive{#if statements.latest}{' · '}Latest issue {formatDay(statements.latest)}{/if}
		{#if statements.checked}{' · '}Last completed mailbox check {formatDay(statements.checked)}{/if}</p>
	{#if statements.state === 'off'}
		<p class="small muted">Automatic collection is off.</p>
	{:else if statements.state === 'waiting'}
		<p class="small">Waiting for the first mailbox check.</p>
	{:else if statements.state !== 'saved'}
		<p class="small">Mailbox paused{#if statements.attempt}{' · '}{formatDay(statements.attempt)}{/if}.
			{#if statements.state === 'safari'}Open Safari with Interceptor enabled on the Mac.
			{:else if statements.state === 'login'}Sign in to Scalable in Safari on the Mac.
			{:else if statements.state === 'more'}More documents remain. Collection continues on the next run.
			{:else}Check Scalable’s mailbox and the Downloads folder on the Mac.{/if}</p>
	{/if}
{/if}

<style>
	.controls { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 0.5rem; }
	label { display: inline-flex; gap: 0.5rem; align-items: center; min-height: var(--target); accent-color: var(--accent); }
	select { width: auto; }
	.change { padding-block: 0.625rem; border-block-start: 1px solid var(--line); font-variant-numeric: tabular-nums; }
	.change .button { margin-inline-start: -0.9375rem; }
	.funding { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(7rem, 100%), 1fr)); gap: 0.75rem; }
	.funding dt { color: var(--muted); font-size: 0.8125rem; }
	.funding dd { overflow-wrap: anywhere; font-weight: 600; font-variant-numeric: tabular-nums; }
	button[aria-pressed='true'] { outline: 2px solid var(--accent); }
</style>
