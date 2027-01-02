<script lang="ts">
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { period, timeline, total } from '#lib/life/returns.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';
	import { rangesOf } from './axis.js';
	import BrokerNotice from './BrokerNotice.svelte';
	import Plot, { type Scale } from './Plot.svelte';

	let { report }: { report: BrokerReturns } = $props();
	const WEEK = 7 * 86_400_000;
	const all = $derived(timeline(report));
	const ranges = $derived(rangesOf(all.map((p) => p.day)));
	const years = $derived([...new Set(all.map((p) => p.day.slice(0, 4)))].toReversed());
	/** The name of a range, or a year. */
	let shown = $state('All');
	let compare = $state(false);
	let showOutliers = $state(false);
	const since = $derived(ranges.find((r) => r.name === shown)?.since);
	const days = $derived(all.filter((p) => (since === undefined ? p.day.startsWith(shown) : p.day >= since)));
	const at = $derived(days.map((p) => Date.parse(p.day)));
	const broker = $derived(days.filter((p) => p.actual !== undefined));
	const fills = $derived(days.filter((p) => p.source === 'Estimate'));
	const corrected = $derived(days.filter((p) => p.original !== null));
	const matches = $derived(days.filter((p) => p.difference !== null)
		.sort((a, b) => Math.abs(b.difference!) - Math.abs(a.difference!)));
	const outliers = $derived(matches.filter((p) => p.actual && Math.abs(p.difference!) * 100 > Math.abs(p.actual)));
	const median = $derived.by(() => {
		const n = matches.length;
		return n ? (Math.abs(matches[Math.floor((n - 1) / 2)]!.difference!) +
			Math.abs(matches[Math.floor(n / 2)]!.difference!)) / 2 : 0;
	});
	const months = $derived([...new Map(days.map((day) => [day.day.slice(0, 7), day])).values()].toReversed());
	const missing = $derived(report.estimates?.missing_months.filter((m) =>
		(since === undefined ? m.startsWith(shown) : m >= since.slice(0, 7)) && !months.some((p) => p.day.startsWith(m))) ?? []);
	const euro = (value: number, signed = false) => formatEur(value / 100, signed);
	// The last measured day, also when it is only a snapshot. An estimate never leads.
	const measured = $derived(days.filter((p) => p.source !== 'Estimate'));
	const latest = $derived(measured.length ? days.indexOf(measured.at(-1)!) : Math.max(0, days.length - 1));
	let index = $derived(latest);
	const picked = $derived(days[index]);
	const values = $derived(days.flatMap((p) => (compare && p.estimate !== null ? [p.value, p.estimate] : [p.value])));
	const next = $derived(picked && compare ? all.find((p) => p.day > picked.day && p.actual !== undefined) : undefined);
	const daily = $derived(report.daily);

	const from = $derived(report.points.length - 2);
	const start = $derived(report.points[from]);
	const end = $derived(report.points.at(-1));
	const result = $derived(period(report.points, from, from + 1));

	let plot = $state<Plot>();
	export function inspect(day: string) {
		if (!days.some((p) => p.day === day)) shown = 'All';
		const position = days.findIndex((p) => p.day === day);
		if (position < 0) return;
		index = position;
		plot?.focus();
	}

	function draw({ x, y }: Scale) {
		const dates = broker.map((p) => Date.parse(p.day));
		let line = '', dots = '', estimates = '', snapshots = '', overlay = '';
		let previous = -Infinity;
		for (const p of days) {
			const date = Date.parse(p.day);
			const left = x(date);
			const top = y(p.value / 100);
			if (p.actual !== undefined) {
				const starts = date - previous > WEEK;
				line += `${starts ? 'M' : 'L'}${left.toFixed(1)} ${top.toFixed(1)}`;
				// A balance with no neighbour within a week has no line, so it gets a dot.
				if (starts && !dates.some((other) => other > date && other - date <= WEEK)) dots += `M${left} ${top}h0.01`;
				previous = date;
			} else if (p.snapshot) {
				snapshots += `M${left - 3.5} ${top - 3.5}h7v7h-7Z`;
			} else {
				estimates += `M${left} ${top - 3.5}l3.5 3.5 -3.5 3.5 -3.5 -3.5Z`;
			}
			if (compare && p.difference !== null && p.estimate !== null) overlay += `M${left} ${y(p.estimate / 100)}h0.01`;
		}
		return { line, dots, estimates, snapshots, overlay };
	}
</script>

<section class="panel block" aria-labelledby="broker-heading">
	<div class="lead">
		<h2 id="broker-heading">Portfolio</h2>
		{#if days.length > 1}
			<div class="steps">
				{#if index !== latest}<button type="button" class="button quiet" onclick={() => (index = latest)}>Latest</button>{/if}
				<button type="button" class="button icon" aria-label="Earlier reading" disabled={index === 0} onclick={() => index--}>‹</button>
				<button type="button" class="button icon" aria-label="Later reading" disabled={index === days.length - 1} onclick={() => index++}>›</button>
			</div>
		{/if}
	</div>
	{#if picked}
		<div>
				<strong class="amount">{euro(picked.value)}</strong>
				<p class="small">{formatDay(picked.day)} · {picked.source === 'Estimate' ? 'Estimated securities and cash' : 'Securities and broker cash'}</p>
		</div>
		{#if days.length > 1}
			<Plot bind:this={plot} bind:index id="broker-date" {at} low={Math.min(...values) / 100} high={Math.max(...values) / 100} value={picked.value / 100}
				label="Date in the chart" says={`${formatDay(picked.day)} · ${picked.source} · ${euro(picked.value)}`}>
				{#snippet children(scale)}
					{const marks = $derived(draw(scale))}
					<path class="estimates" d={marks.estimates} />
					<path class="line" d={marks.line} />
					<path class="dots" d={marks.dots} />
					<path class="snapshots" d={marks.snapshots} />
					<path class="overlay" d={marks.overlay} />
				{/snippet}
			</Plot>
		{/if}
		{#if fills.length || measured.length > broker.length || compare}
			<ul class="key small" role="list">
				{#if broker.length}<li class="line">Scalable</li>{/if}
				{#if measured.length > broker.length}<li class="snapshots">Snapshot</li>{/if}
				{#if fills.length}<li class="estimates">Estimate</li>{/if}
				{#if compare && matches.length}<li class="overlay">Same-day estimate</li>{/if}
			</ul>
		{/if}
		{#if ranges.length > 1 || years.length > 1}
			<div class="ranges">
				{#if ranges.length > 1}
					<div class="segments" role="group" aria-label="Time range">
						{#each ranges as r (r.name)}<label><input type="radio" name="broker-range" value={r.name} bind:group={shown} />{r.name}</label>{/each}
					</div>
				{/if}
				{#if years.length > 1}
					<select class="input" aria-label="Year" value={since === undefined ? shown : ''} onchange={(e) => (shown = e.currentTarget.value || 'All')}>
						<option value="">Year</option>
						{#each years as y (y)}<option value={y}>{y}</option>{/each}
					</select>
				{/if}
			</div>
		{/if}
		<dl>
			{#if measured.length > 1}
				{const first = $derived(measured[0]!)}
				<div>
					<dt>Change, with deposits</dt>
					<dd>{euro(measured.at(-1)!.value - first.value, true)}</dd>
					<dd class="small muted">since {formatDay(first.day)}</dd>
				</div>
			{/if}
			{#if result && result.gain !== null && end}
				<div>
					<dt><a href="/finance/investments/records#performance">{start ? 'Investment gain' : 'Estimated gain'}</a></dt>
					<dd>{euro(result.gain, true)}</dd>
					<dd class="small muted">since {start ? formatDay(start.day) : 'the first booking'}</dd>
				</div>
			{/if}
		</dl>
		{#if !broker.length}
			<p class="small">No Scalable chart for this period. Showing available snapshots and estimates.</p>
		{/if}
		{#if picked.source === 'Estimate'}
			<p class="small">No recorded balance on this date. This estimate uses posted cash and same-day prices for all positions.</p>
		{/if}
		{#if picked.model && (compare || picked.source === 'Estimate')}
			<p class="small">Reconstructed securities {euro(picked.model.securities)} · Cash {euro(picked.model.cash)}</p>
			{#if picked.original !== null && picked.estimate !== null}
				<p class="small">Verified share adjustment ({picked.adjustments.map((a) => a.factor + '×').join(', ')}) · Original estimate {euro(picked.original)} · Corrected estimate <strong>{euro(picked.estimate)}</strong></p>
			{/if}
		{/if}
	{/if}
	<BrokerNotice {report} />
	{#if picked}
		<details>
			<summary>About these readings</summary>
			<div class="block">
				<p class="small">
					{broker.length} Scalable {broker.length === 1 ? 'balance' : 'balances'}{#if measured.length > broker.length}, {measured.length - broker.length} saved {measured.length - broker.length === 1 ? 'snapshot' : 'snapshots'}{/if}{#if fills.length}, {fills.length} estimated {fills.length === 1 ? 'gap' : 'gaps'}{/if}
				</p>
				{#if picked.snapshot}
					<p class="small">Saved snapshot {euro(total(picked.snapshot))} · Securities {euro(picked.snapshot.securities)} · Cash {euro(picked.snapshot.cash)}</p>
				{/if}
				{#if daily?.state === 'saved'}<p class="small muted">Daily snapshot · {formatDay(daily.day)}</p>{/if}
				{#if missing.length}
					<p class="small muted">No complete value for {missing.map(formatMonth).join(' · ')}.</p>
				{/if}
				{#if report.estimates && (compare || !broker.length)}
					<p class="small muted">Across all years, {report.estimates.values.length} reconstructed dates use prices for {report.estimates.priced} of {report.estimates.instruments} securities.</p>
				{/if}
				{#if matches.length}
					<label><input type="checkbox" bind:checked={compare} /> Compare estimates</label>
				{/if}
				{#if compare && matches.length}
					<div class="comparison">
						<p>{matches.length} matched dates · Median absolute gap <b>{euro(median)}</b> · {outliers.length} over 1%</p>
						{#if corrected.length}
							<details>
								<summary>Verified share adjustments on {corrected.length} {corrected.length === 1 ? 'date' : 'dates'}</summary>
								<p class="small">Historical quotes already reflect later share issues. Only reconstructed share counts change.</p>
								<div class="gaps">
									{#each corrected as p (p.day)}
										<button type="button" class="button quiet" aria-pressed={p.day === picked.day} onclick={() => (index = days.indexOf(p))}>
											{formatDay(p.day)} · {euro(p.estimate! - p.original!, true)}
										</button>
									{/each}
								</div>
							</details>
						{/if}
						{#if picked.difference !== null && picked.estimate !== null}
							<p>{formatDay(picked.day)} · Estimate {euro(picked.estimate)} · <b>{euro(picked.difference, true)}</b> vs Scalable
								{#if picked.actual}({(100 * picked.difference / Math.abs(picked.actual)).toFixed(2)}%){/if}
							</p>
							{#if picked.model?.possible_basis}
								<p class="small">Trade prices suggest a possible {picked.model.possible_basis.factor}× unit adjustment. Applying it would leave a gap of {euro(picked.difference + picked.model.possible_basis.extra, true)}. The broker history contains no matching split record. The estimate stays unchanged.</p>
							{/if}
							{#if picked.repeated}
								<p class="small">Scalable repeated the previous balance. The security quotes may have updated at a different time.</p>
							{/if}
							{#if next?.actual !== undefined}
								<p class="small">Against the next Scalable balance on {formatDay(next.day)}, the same estimate differs by {euro(picked.estimate - next.actual, true)}. Prices and cash can change between readings.</p>
							{/if}
						{:else if picked.actual === undefined}
							<p class="small">Scalable has no chart reading for {formatDay(picked.day)}. It stays outside the gap statistics.</p>
						{:else}
							<p class="small">No complete estimate for {formatDay(picked.day)}. Choose a difference below.</p>
						{/if}
						<div class="controls">
							<h3>Largest differences</h3>
							{#if outliers.length}
								<label><input type="checkbox" bind:checked={showOutliers} /> Show all gaps over 1%</label>
							{/if}
						</div>
						<div class="gaps">
							{#each showOutliers && outliers.length ? outliers : matches.slice(0, 5) as p (p.day)}
								<button type="button" class="button quiet" aria-pressed={p.day === picked.day} onclick={() => (index = days.indexOf(p))}>
									{formatDay(p.day)} · {euro(p.difference!, true)}
								</button>
							{/each}
						</div>
						<p class="small muted">Differences compare the estimate with Scalable on the same Berlin date. Quote times can differ. Estimates stay outside measured gains and plan comparisons.</p>
					</div>
				{/if}
				<details>
					<summary>Latest available value per month</summary>
					<table>
						<caption class="small muted">Scalable securities and cash in euros</caption>
						<thead><tr><th scope="col">Date</th><th scope="col">Source</th><th scope="col">Value</th></tr></thead>
						<tbody>
							{#each months as p (p.day)}
								<tr><th scope="row">{formatDay(p.day)}</th><td>{p.source}</td><td>{euro(p.value)}</td></tr>
							{/each}
						</tbody>
					</table>
				</details>
			</div>
		</details>
	{/if}
</section>

<style>
	.lead, .controls { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 0.25rem 0.5rem; }
	.lead { min-height: var(--target); margin-block: -0.375rem; }
	.amount { font-size: clamp(1.875rem, 1.5rem + 1.55vw, 2.75rem); font-weight: 660; letter-spacing: -0.035em; line-height: 1.15; }
	.steps { display: flex; align-items: center; margin-inline-end: -0.5rem; }
	.steps .icon { font-size: 1.5rem; }
	.ranges { display: flex; flex-wrap: wrap; align-items: center; gap: 0.5rem; }
	.ranges select { width: auto; border-radius: calc(var(--target) / 2); }
	.segments > label { padding-inline: 0.8125rem; }
	dl { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(9rem, 100%), 1fr)); gap: 0.5rem 1rem; padding-block-start: 0.25rem; }
	dl > div { display: grid; align-content: start; }
	dt { color: var(--muted); font-size: 0.8125rem; }
	dd { font-variant-numeric: tabular-nums; }
	dd:not(.small) { font-size: 1.125rem; font-weight: 620; }
	path { fill: none; stroke-linejoin: round; stroke-linecap: round; }
	path.line { stroke: var(--accent); stroke-width: 2; }
	path.dots { stroke: var(--accent); stroke-width: 8; }
	path.snapshots { fill: var(--accent); }
	path.estimates { stroke: var(--muted); stroke-width: 1.5; }
	path.overlay { stroke: var(--warn); stroke-width: 5; }
	summary { min-height: var(--target); align-content: center; cursor: pointer; }
	label { display: inline-flex; gap: 0.5rem; align-items: center; min-height: var(--target); accent-color: var(--accent); }
	.key { display: flex; flex-wrap: wrap; gap: 0.25rem 1rem; }
	.key li::before { content: ''; display: inline-block; margin-inline-end: 0.5rem; vertical-align: middle; }
	.key .line::before { width: 1rem; border-top: 2px solid var(--accent); }
	.key .snapshots::before { width: 0.4375rem; height: 0.4375rem; background: var(--accent); }
	.key .estimates::before { width: 0.4375rem; height: 0.4375rem; border: 1.5px solid var(--muted); rotate: 45deg; }
	.key .overlay::before { width: 0.375rem; height: 0.375rem; border-radius: 50%; background: var(--warn); }
	.comparison { display: grid; gap: 0.5rem; border-inline-start: 0.2rem solid var(--accent); padding-inline-start: 1rem; }
	.gaps { display: flex; flex-wrap: wrap; gap: 0.5rem; margin-block: 0.5rem; }
	button[aria-pressed='true'] { outline: 2px solid var(--accent); }
	table { width: 100%; border-collapse: collapse; font-size: 0.875rem; font-variant-numeric: tabular-nums; }
	caption { text-align: start; }
	th, td { padding-block: 0.5rem; text-align: start; border-block-end: 1px solid var(--line); font-weight: 500; }
	th:last-child, td:last-child { text-align: end; }
</style>
