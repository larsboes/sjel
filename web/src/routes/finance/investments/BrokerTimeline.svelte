<script lang="ts">
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { timeline, total } from '#lib/life/returns.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';

	let { report }: { report: BrokerReturns } = $props();
	const daily = $derived(report.daily);
	const all = $derived(timeline(report));
	const years = $derived([...new Set(all.map((p) => p.day.slice(0, 4)))].toReversed());
	let year = $state('');
	let compare = $state(false);
	let showOutliers = $state(false);
	const days = $derived(all.filter((p) => p.day.startsWith(year)));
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
		m.startsWith(year) && !months.some((p) => p.day.startsWith(m))) ?? []);
	const euro = (value: number, signed = false) => formatEur(value / 100, signed);
	// The last measured day, also when it is only a snapshot. An estimate never leads.
	const latest = $derived(days.findLastIndex((p) => p.source !== 'Estimate'));
	let index = $derived(Math.max(0, latest < 0 ? days.length - 1 : latest));
	const picked = $derived(days[index]);
	const review = $derived(report.reconciliation);
	const statements = $derived(report.statements);
	const changes = $derived(review?.changes.filter((p) => p.day.startsWith(year)).toReversed() ?? []);
	const open = $derived(changes.filter((p) => p.remaining !== 0));
	const estimated = $derived(changes.filter((p) => p.interest !== 0));
	const matched = $derived(changes.filter((p) => !p.remaining && !p.interest));
	let showMatched = $state(false);
	let slider = $state<HTMLInputElement>();
	function inspect(day: string) {
		const position = days.findIndex((p) => p.day === day);
		if (position < 0) return;
		index = position;
		// Safari does not scroll to a slider that gets the focus.
		slider?.focus({ preventScroll: true });
		slider?.closest('figure')?.scrollIntoView({ block: 'center' });
	}
	const next = $derived(picked && compare ? all.find((p) => p.day > picked.day && p.actual !== undefined) : undefined);
	const description = $derived(picked ? [formatDay(picked.day), picked.source, euro(picked.value)].join(' · ') : '');

	// One unit is one pixel, so that lines and marks keep their size on a phone.
	let width = $state(700);
	const plot = $derived.by(() => {
		if (days.length < 2) return null;
		const first = Date.parse(days[0]!.day);
		const span = Date.parse(days.at(-1)!.day) - first;
		const values = days.flatMap((p) => compare && p.estimate !== null ? [p.value, p.estimate] : [p.value]);
		const low = Math.min(...values);
		const high = Math.max(...values);
		const y = (v: number) => high === low ? 90 : 168 - (v - low) / (high - low) * 156;
		const coords = days.map((p) => ({
			x: 8 + (width - 16) * (Date.parse(p.day) - first) / span, y: y(p.value)
		}));
		const week = 7 * 86400000;
		const measured = days.filter((p) => p.actual !== undefined).map((p) => Date.parse(p.day));
		let line = '', dots = '', estimates = '', snapshots = '', overlay = '';
		let previous = -Infinity;
		for (const [i, p] of days.entries()) {
			const { x, y: top } = coords[i]!;
			const date = Date.parse(p.day);
			if (p.actual !== undefined) {
				const starts = date - previous > week;
				line += (starts ? 'M' : 'L') + x + ' ' + top;
				// A balance with no neighbour within a week has no line, so it gets a dot.
				if (starts && !measured.some((other) => other > date && other - date <= week)) dots += 'M' + x + ' ' + top + 'h0.01';
				previous = date;
			} else if (p.snapshot) {
				snapshots += 'M' + (x - 3) + ' ' + (top - 3) + 'h6v6h-6Z';
			} else {
				estimates += 'M' + x + ' ' + (top - 4) + 'l4 4 -4 4 -4 -4Z';
			}
			if (compare && p.difference !== null && p.estimate !== null) {
				overlay += 'M' + x + ' ' + y(p.estimate) + 'h0.01';
			}
		}
		return { coords, line, dots, estimates, snapshots, overlay, low, high };
	});
</script>

{#if all.length || daily || statements}
	<section class="panel block" aria-labelledby="broker-heading">
		<div class="controls">
			<h2 id="broker-heading">Scalable portfolio</h2>
			{#if years.length > 1}
				<label>Period
					<select class="input" bind:value={year}>
						<option value="">All years</option>
						{#each years as y (y)}<option value={y}>{y}</option>{/each}
					</select>
				</label>
			{/if}
		</div>
		{#if picked}
			<div class="controls">
				<div>
					<strong class="amount">{euro(picked.value)}</strong>
					<p class="small">{formatDay(picked.day)} · {picked.source} · Securities and broker cash</p>
				</div>
				{#if matches.length}
					<label><input type="checkbox" bind:checked={compare} /> Compare estimates</label>
				{/if}
			</div>
			{#if plot}
				{const cursor = $derived(plot.coords[index]!)}
				<figure>
					<figcaption class="small muted">
						{#if broker.length}<span>━ {broker.length} Scalable {broker.length === 1 ? 'balance' : 'balances'}</span>{/if}
						{#if days.length > broker.length + fills.length}<span>■ Saved snapshot</span>{/if}
						{#if fills.length}<span>◇ {fills.length} estimated {fills.length === 1 ? 'gap' : 'gaps'}</span>{/if}
						{#if compare && matches.length}<span>● Same-day estimates</span>{/if}
					</figcaption>
					<div class="scale small muted">{euro(plot.high)}</div>
					<div class="plot" bind:clientWidth={width}>
						<svg viewBox="0 0 {width} 180" aria-hidden="true">
							<path d="M8 12H{width - 8} M8 90H{width - 8} M8 168H{width - 8}" stroke="var(--line)" />
							<path d={plot.line} stroke="var(--accent)" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" />
							<path d={plot.dots} stroke="var(--accent)" stroke-width="7" stroke-linecap="round" />
							<path d={plot.snapshots} fill="currentColor" />
							<path d={plot.estimates} stroke="currentColor" stroke-width="2" />
							<path d={plot.overlay} stroke="currentColor" stroke-linecap="round" stroke-width="4" />
							<line x1={cursor.x} x2={cursor.x} y1="2" y2="178" stroke="currentColor" stroke-dasharray="3 3" />
							<circle cx={cursor.x} cy={cursor.y} r="5" fill="var(--accent)" stroke="currentColor" />
						</svg>
					</div>
					<div class="scale small muted">{euro(plot.low)}</div>
					<div class="controls small muted"><span>{formatDay(days[0]!.day)}</span><span>{formatDay(days.at(-1)?.day)}</span></div>
					<div class="controls">
						<button type="button" class="button quiet" disabled={index === 0} onclick={() => index--}>Earlier</button>
						<label for="broker-date" class="small">{formatDay(picked.day)}</label>
						<button type="button" class="button quiet" disabled={index === days.length - 1} onclick={() => index++}>Later</button>
					</div>
					<input id="broker-date" bind:this={slider} type="range" min="0" max={days.length - 1} step="1" bind:value={index} aria-valuetext={description} />
				</figure>
			{/if}
			{#if !broker.length}
				<p class="small">No Scalable chart for this period. Showing available snapshots and estimates.</p>
			{/if}
			{#if picked.snapshot}
				<p class="small">Saved snapshot {euro(total(picked.snapshot))} · Securities {euro(picked.snapshot.securities)} · Cash {euro(picked.snapshot.cash)}</p>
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
						<p>Estimate {euro(picked.estimate)} · <b>{euro(picked.difference, true)}</b> vs Scalable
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
						<p class="small">Scalable has no chart reading for this date. It stays outside the gap statistics.</p>
					{:else}
						<p class="small">No complete estimate for this date. Choose a difference below.</p>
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
					<caption>Scalable securities and cash in euros</caption>
					<thead><tr><th scope="col">Date</th><th scope="col">Source</th><th scope="col">Value</th></tr></thead>
					<tbody>
						{#each months as p (p.day)}
							<tr><th scope="row">{formatDay(p.day)}</th><td>{p.source}</td><td>{euro(p.value)}</td></tr>
						{/each}
					</tbody>
				</table>
			</details>
		{/if}
		{#if review || statements}
			<details>
				<summary>
					Statements and funding{#if review}{' · '}{matched.length} matched · {estimated.length} estimated · {open.length} open{/if}
					{#if statements && ['check', 'safari', 'login'].includes(statements.state)}{' · '}Mailbox paused{/if}
				</summary>
				{#if review}
					<p class="small muted">All years through {formatDay(review.through)}</p>
					<dl class="funding">
						<div><dt>Posted funding</dt><dd>{euro(review.posted)}</dd></div>
						<div><dt>Implied funding</dt><dd>{euro(review.implied)}</dd></div>
						<div><dt>Difference</dt><dd>{euro(review.posted - review.implied, true)}</dd></div>
					</dl>
					<p class="small muted">Scalable’s valuation minus its absolute return gives implied funding. Each row shows a change in the difference. These explanations leave cash flows and plan results unchanged.</p>
					<div class="controls">
						<strong>{year || 'All years'} · {changes.length} changes</strong>
						{#if matched.length}
							<label><input type="checkbox" bind:checked={showMatched} /> Include matches</label>
						{/if}
					</div>
					{#each changes.filter((p) => showMatched || p.interest || p.remaining) as row (row.day)}
						<div class="change">
							<div class="controls">
								<button type="button" class="button quiet" aria-pressed={picked?.day === row.day}
									onclick={() => inspect(row.day)}>View {formatDay(row.day)} on chart</button>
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
			</details>
		{/if}
		{#if report.estimates && (compare || !broker.length)}
			<p class="small muted">Across all years, {report.estimates.values.length} reconstructed dates use prices for {report.estimates.priced} of {report.estimates.instruments} securities.</p>
		{/if}
		{#if missing.length}
			<p class="small muted">No complete value for {missing.map(formatMonth).join(' · ')}.</p>
		{/if}
		{#if daily}
			<p class="small muted">
				{#if daily.state === 'saved'}
					Daily snapshot · {formatDay(daily.day)}
				{:else}
					{daily.stage === 'prices' ? 'Snapshot saved. Price history paused' : daily.stage === 'chart' ? 'Snapshot saved. Scalable chart refresh paused' : 'Daily snapshot paused'} · {formatDay(daily.day)}.
					{#if daily.state === 'login'}
						Run <code>sc login --local-read-only</code> on the Mac.
					{:else}
						Check <code>finance/finance broker-daily</code> on the Mac.
					{/if}
				{/if}
			</p>
		{/if}
	</section>
{/if}

<style>
	section { font-variant-numeric: tabular-nums; min-inline-size: 0; }
	figure { margin: 0; }
	.controls, .gaps { display: flex; flex-wrap: wrap; align-items: center; gap: .5rem; }
	.controls { justify-content: space-between; }
	.amount { font-size: clamp(1.6rem, 4vw, 2.4rem); line-height: 1.15; letter-spacing: -.03em; }
	.scale { text-align: end; }
	svg, input[type="range"] { inline-size: 100%; display: block; }
	/* The width of the drawing must not hold the panel open when the window gets narrower. */
	.plot { overflow: hidden; block-size: 11.25rem; }
	svg { fill: none; block-size: 100%; }
	figcaption { display: flex; flex-wrap: wrap; gap: .25rem 1rem; }
	input, select, label { min-block-size: 2.75rem; accent-color: var(--accent); }
	label { display: inline-flex; gap: .5rem; align-items: center; }
	.comparison { border-inline-start: .2rem solid var(--accent); padding-inline-start: 1rem; }
	.gaps { margin-block: .5rem; }
	.change { padding-block: .625rem; border-block-start: 1px solid var(--line); }
	.change p { margin-block: .35rem; }
	.funding { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(9rem, 100%), 1fr)); gap: .75rem; }
	.funding dt { color: var(--muted); font-size: .85rem; }
	.funding dd { margin: 0; overflow-wrap: anywhere; font-weight: 600; }
	button[aria-pressed="true"] { outline: 2px solid var(--accent); }
	summary { cursor: pointer; padding-block: .85rem; }
	table { inline-size: 100%; font-size: .875rem; }
	th, td { padding-block: .5rem; text-align: start; border-block-end: 1px solid var(--line); }
	th:last-child, td:last-child { text-align: end; }
	code { overflow-wrap: anywhere; }
</style>
