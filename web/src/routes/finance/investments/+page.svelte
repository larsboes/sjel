<script lang="ts">
	import { formatDay, formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import FinanceHead from '#lib/ui/FinanceHead.svelte';
	import PriceChart from './PriceChart.svelte';

	let { data } = $props();

	const risk = $derived(data.finance?.risk ?? null);
	const guide = $derived(data.finance?.guide ?? null);
	const holdings = $derived(data.holdings ?? []);

	const maxExposure = $derived(
		Math.max(1, ...holdings.map((h) => toNumber(h.exposureEur) ?? toNumber(h.valueEur) ?? 0))
	);
	const hasLeverage = $derived(holdings.some((h) => h.leveragedExtra > 0));
	const hasStressTests = $derived(
		Boolean(risk && (risk.crashes.length || risk.single_falls.length || risk.derivatives.length))
	);

	function stepState(state: string, reached: boolean | null): string {
		if (reached === true) return `Reached · ${state === 'decided' ? 'decided' : 'proposal'}`;
		if (state === 'proposed') return 'Proposal';
		if (state === 'decided') return 'Decided';
		return 'Done';
	}
</script>

<div class="inv-page" data-wide>
	<FinanceHead age={data.age} heading="Investments" />

	{#if !data.finance}
		<section class="panel">
			<p class="muted">
				No finance snapshot yet. Push it from your Mac with <code>web/push-snapshots --finance</code>.
			</p>
		</section>
	{:else}
		<div class="summary-strip">
			<div class="panel metric">
				<span class="muted small">Securities</span>
				<strong class="number">{formatEur(risk?.securities_eur ?? data.finance.net_worth?.by_kind.find((k) => k.kind === 'securities')?.total_eur ?? null)}</strong>
			</div>
			<div class="panel metric">
				<span class="muted small">Spread</span>
				<strong class="number">{risk?.effective_holdings ? `${risk.effective_holdings} equal` : 'Unknown'}</strong>
			</div>
			<div class="panel metric">
				<span class="muted small">Free to invest</span>
				<strong class="number">{guide?.money?.free_eur ? formatEur(guide.money.free_eur) : 'No rule'}</strong>
			</div>
			<div class="panel metric">
				<span class="muted small">Company limit</span>
				<strong class="number">{guide?.limit_pct ? `${guide.limit_pct}%` : '–'}</strong>
			</div>
		</div>

		<section class="panel block">
			<div class="row">
				<h2>Holdings <span class="count">{holdings.length}</span></h2>
				{#if hasLeverage}
					<div class="legend small muted">
						<span class="swatch base"></span> Market value
						<span class="swatch lev"></span> Extra from leverage
					</div>
				{/if}
			</div>
			<p class="muted small">
				One row per company combining exposure, market value, gain, underlying positions and planned price steps.
				{#if risk?.as_of}As of {formatDay(risk.as_of)}.{/if}
			</p>

			{#if !holdings.length}
				<p class="empty">No positions yet.</p>
			{:else}
				<div class="holdings">
					{#each holdings as h (h.name)}
						{const baseVal = $derived(Math.max(0, (toNumber(h.exposureEur) ?? toNumber(h.valueEur) ?? 0) - h.leveragedExtra))}
						{const basePct = $derived((baseVal / maxExposure) * 100)}
						{const levPct = $derived((h.leveragedExtra / maxExposure) * 100)}
						<details class="holding">
							<summary class="holding-summary">
								<div class="holding-main">
									<div class="holding-title">
										<span class="name">{h.name}</span>
										{#if h.fund}<span class="tag">Fund</span>{/if}
										{#if h.overLimit}<span class="tag danger">Over limit</span>{/if}
										{#if h.reachedSteps > 0}<span class="tag strong">{h.reachedSteps} step reached</span>{/if}
									</div>
									<span class="facts number">
										<span>{formatPct(h.exposurePct ?? h.sharePct)}</span>
										{#if h.gainEur != null}
											<span class={((toNumber(h.gainEur) ?? 0) >= 0) ? 'gain-pos' : 'gain-neg'}>
												{formatEur(h.gainEur, true)}
											</span>
										{/if}
										<strong>{formatEur(h.exposureEur ?? h.valueEur)}</strong>
									</span>
								</div>
								<div class="track" aria-hidden="true">
									<div class="fill base" style="width: {basePct}%;"></div>
									{#if h.leveragedExtra > 0}
										<div class="fill lev" style="width: {levPct}%;"></div>
									{/if}
								</div>
							</summary>

							<div class="holding-body">
								{#if h.positions.length}
									<section class="sub">
										<h3>Positions</h3>
										<ul class="rows" role="list">
											{#each h.positions as p (p.isin + p.account)}
												<li class="row">
													<div>
														<span class="small"><strong>{p.name}</strong></span>
														<p class="muted small">{p.accountName} · {p.isin}</p>
													</div>
													<span class="facts number">
														<span>{formatPct(p.share_pct)}</span>
														<span>{formatEur(p.gain_eur, true)}</span>
														<strong>{formatEur(p.value_eur)}</strong>
													</span>
												</li>
											{/each}
										</ul>
									</section>
								{/if}

								{#each h.guides as g (g.isin)}
									<section class="sub">
										<PriceChart position={g} />
										{#if g.steps.length}
											<h3>Price steps</h3>
											<ul class="rows" role="list">
												{#each g.steps as step, i (i)}
													{const cond = $derived(step.when === 'above' ? `At ${formatEur(step.price_eur)}` : `Week closes below ${formatEur(step.price_eur)}`)}
													{const action = $derived(step.quantity ? `Sell ${step.quantity}` : (step.note ?? 'Decide'))}
													<li class="row">
														<div>
															<span class="small"><strong>{cond}: {action}</strong></span>
															<p class="muted small">
																{stepState(step.state, step.reached)}{step.proceeds_eur ? ` · brings ${formatEur(step.proceeds_eur)}` : ''}
															</p>
														</div>
														<span class="facts number">
															<span>{formatPct(step.away_pct)}</span>
															<strong>{formatEur(step.gain_eur, true)}</strong>
														</span>
													</li>
												{/each}
											</ul>
										{/if}
									</section>
								{/each}
							</div>
						</details>
					{/each}
				</div>
			{/if}
		</section>

		{#if hasStressTests && risk}
			<details class="panel block stress">
				<summary class="stress-summary">
					<h2>Stress tests &amp; leverage</h2>
					<span class="muted small">Market falls, single-company falls and leveraged certificates</span>
				</summary>
				<div class="stress-grid">
					{#if risk.crashes.length}
						<section class="sub">
							<h3>If everything falls</h3>
							<ul class="rows" role="list">
								{#each risk.crashes as c (c.fall_pct)}
									<li class="row">
										<div>
											<span class="name">−{formatPct(c.fall_pct)}</span>
											{#if c.knocked_out.length}
												<p class="muted small">Knocked out: {c.knocked_out.join(', ')}</p>
											{/if}
										</div>
										<span class="facts number">
											<span>Loss {formatEur(c.loss_eur)}</span>
											<strong>After {formatEur(c.net_worth_after_eur)}</strong>
										</span>
									</li>
								{/each}
							</ul>
						</section>
					{/if}
					{#if risk.single_falls.length}
						<section class="sub">
							<h3>If one company falls</h3>
							<ul class="rows" role="list">
								{#each risk.single_falls as f (f.name + f.fall_pct)}
									<li class="row">
										<div>
											<span class="name">{f.name} −{formatPct(f.fall_pct)}</span>
											{#if f.knocked_out.length}
												<p class="muted small">Knocked out: {f.knocked_out.join(', ')}</p>
											{/if}
										</div>
										<span class="facts number">
											<span>Loss {formatEur(f.loss_eur)}</span>
											<strong>{formatPct(f.loss_pct)} of NW</strong>
										</span>
									</li>
								{/each}
							</ul>
						</section>
					{/if}
					{#if risk.derivatives.length}
						<section class="sub">
							<h3>Leveraged certificates</h3>
							<ul class="rows" role="list">
								{#each risk.derivatives as d (d.isin)}
									<li class="row">
										<div>
											<span class="name">{d.name}</span>
											<p class="muted small">{d.company}: KO at −{formatPct(d.knock_out_fall_pct)}{d.stale ? ' · stale data' : ''}</p>
										</div>
										<span class="facts number">
											<span>{d.leverage}×</span>
											<span>{formatEur(d.value_eur)}</span>
											<strong>{formatEur(d.exposure_eur)}</strong>
										</span>
									</li>
								{/each}
							</ul>
						</section>
					{/if}
				</div>
			</details>
		{/if}
	{/if}
</div>

<style>
	.inv-page {
		display: grid;
		gap: 1.25rem;
	}
	.summary-strip {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(11rem, 100%), 1fr));
		gap: 0.75rem;
	}
	.metric {
		display: grid;
		gap: 0.125rem;
	}
	.metric strong {
		font-size: 1.25rem;
	}
	.legend {
		display: inline-flex;
		align-items: center;
		gap: 0.5rem;
	}
	.swatch {
		display: inline-block;
		width: 0.625rem;
		height: 0.625rem;
		border-radius: 2px;
	}
	.swatch.base {
		background: var(--accent);
	}
	.swatch.lev {
		background: var(--warn);
	}
	.holdings {
		display: grid;
	}
	.holding + .holding {
		border-top: 1px solid var(--line);
	}
	.holding-summary {
		display: grid;
		gap: 0.4375rem;
		padding: 0.875rem 0;
		cursor: pointer;
	}
	.holding-summary::before {
		display: none;
	}
	.holding-main {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		justify-content: space-between;
		gap: 0.25rem 1rem;
	}
	.holding-title {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
	}
	.track {
		display: flex;
		height: 0.5rem;
		border-radius: 999px;
		background: var(--fill);
		overflow: hidden;
	}
	.fill.base {
		background: var(--accent);
	}
	.fill.lev {
		background: var(--warn);
	}
	.holding-body {
		display: grid;
		gap: 1rem;
		padding: 0 0 1rem;
	}
	.sub {
		display: grid;
		gap: 0.5rem;
	}
	.gain-pos {
		color: var(--accent);
	}
	.gain-neg {
		color: var(--danger);
	}
	.stress-summary {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0.5rem 1rem;
		cursor: pointer;
	}
	.stress-grid {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(18rem, 100%), 1fr));
		gap: 1rem;
		padding-top: 0.75rem;
	}
</style>
