<script lang="ts">
	import { formatDay, formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import Bar from '#lib/ui/Bar.svelte';
	import FinanceHead from '#lib/ui/FinanceHead.svelte';
	import Plan from './Plan.svelte';
	import Allocation from './Allocation.svelte';
	import BrokerTimeline from './BrokerTimeline.svelte';
	import Performance from './Performance.svelte';
	import Funding from './Funding.svelte';
	import PriceChart from './PriceChart.svelte';
	import ValueChart from './ValueChart.svelte';
	import Month from './Month.svelte';
	import Rules from './Rules.svelte';
	import Sale from './Sale.svelte';

	let { data } = $props();

	const risk = $derived(data.finance?.risk ?? null);
	const guide = $derived(data.finance?.guide ?? null);
	const holdings = $derived(data.holdings ?? []);

	const custodians = $derived([
		...new Set(
			(data.finance?.net_worth?.accounts ?? [])
				.filter((a) => a.kind === 'securities' && a.value_eur !== null)
				.map((a) => a.institution ?? a.name)
		)
	]);

	const review = $derived(holdings.filter((h) => h.overLimit || h.reachedSteps > 0));
	let reviewing = $state(false);
	const visible = $derived(reviewing && review.length ? review : holdings);
	const maxExposure = $derived(
		Math.max(1, ...holdings.map((h) => toNumber(h.exposureEur) ?? toNumber(h.valueEur) ?? 0))
	);
	const hasLeverage = $derived(visible.some((h) => h.leveragedExtra > 0));
	const hasStressTests = $derived(
		Boolean(risk && (risk.crashes.length || risk.single_falls.length || risk.derivatives.length))
	);

	/** The holding of a company on this page. */
	function holdingLink(company: string): string | null {
		const i = holdings.findIndex((h) => h.name.toLowerCase() === company.toLowerCase());
		return i < 0 ? null : `#holding-${i}`;
	}

	function stepState(state: string, reached: boolean | null): string {
		if (reached === true) return `Reached · ${state === 'decided' ? 'decided' : 'proposal'}`;
		if (state === 'proposed') return 'Proposal';
		if (state === 'decided') return 'Decided';
		return 'Done';
	}
</script>

<div class="inv-page" data-wide>
	<FinanceHead age={data.age} heading="Investments" />
	{#if data.own.rules}
		<Rules report={data.own.rules} {holdingLink} mix={Boolean(data.finance?.allocation)} plan={Boolean(data.finance?.policy)} />
	{/if}
	{#if data.own.month}
		<Month report={data.own.month} plan={Boolean(data.finance?.policy)} />
	{/if}
	{#if data.finance?.broker_returns}
		<BrokerTimeline report={data.finance.broker_returns} />
	{/if}
	<Funding report={data.finance?.broker_returns ?? null} plan={data.planning} saved={data.saved} history={data.history} />

	{#if !data.finance}
		<section class="panel">
			<p class="muted">
				No finance snapshot yet. Push it from your Mac with <code>web/push-snapshots --finance</code>.
			</p>
		</section>
	{:else}
		<dl class="figures">
			<div>
				<dt>Securities</dt>
				<dd>{formatEur(risk?.securities_eur ?? data.finance.net_worth?.by_kind.find((k) => k.kind === 'securities')?.total_eur ?? null)}</dd>
			</div>
			<div>
				<dt>Spread</dt>
				<dd>{risk?.effective_holdings ? `${risk.effective_holdings} equal` : 'Unknown'}</dd>
			</div>
			<div>
				<dt>Free to invest</dt>
				<dd>{guide?.money?.free_eur ? formatEur(guide.money.free_eur) : 'No rule'}</dd>
			</div>
			<div>
				<dt>Company limit</dt>
				<dd>{guide?.limit_pct ? `${guide.limit_pct}%` : '–'}</dd>
			</div>
		</dl>

		{#if data.finance.broker_returns?.portfolio.length && data.history.length}
			<details>
				<summary>All securities accounts · Value and cost excluding cash</summary>
				<ValueChart history={data.history} missing={data.finance.net_worth?.securities?.missing ?? []} />
			</details>
		{:else}
			<ValueChart history={data.history} missing={data.finance.net_worth?.securities?.missing ?? []} />
		{/if}
		{#if data.finance.broker_returns}
			<Performance report={data.finance.broker_returns} />
		{/if}
		{#if data.finance.allocation}
			<Allocation report={data.finance.allocation} problem={data.planning.problem} value={data.planning.value} />
		{/if}

		<section class="panel block">
			<div class="row">
				<h2>Holdings <span class="count">{visible.length < holdings.length ? `${visible.length} of ` : ''}{holdings.length}</span></h2>
				{#if hasLeverage}
					<div class="legend small muted">
						<span class="swatch base"></span> Market value
						<span class="swatch lev"></span> Extra from leverage
					</div>
				{/if}
			</div>
			<div class="row">
				{#if review.length}
					<label class="chip">
						<input type="checkbox" bind:checked={reviewing} />
						Over limit or step reached <span class="number">{review.length}</span>
					</label>
				{/if}
				<p class="muted small">
					{#if risk?.as_of}As of {formatDay(risk.as_of)}{/if}
					{#if risk?.as_of && guide?.as_of !== risk.as_of} · {/if}
					{#if !guide}Price steps unavailable
					{:else if guide.as_of !== risk?.as_of}Guide of {formatDay(guide.as_of)}{/if}
				</p>
			</div>

			{#if !holdings.length}
				<p class="empty">No positions yet.</p>
			{:else}
				<div class="holdings">
					{#each visible as h (h.name)}
						{const baseVal = $derived(Math.max(0, (toNumber(h.exposureEur) ?? toNumber(h.valueEur) ?? 0) - h.leveragedExtra))}
						{const basePct = $derived((baseVal / maxExposure) * 100)}
						{const levPct = $derived((h.leveragedExtra / maxExposure) * 100)}
						<details class="holding" id="holding-{holdings.indexOf(h)}" name="holding" open={reviewing && visible.length === 1}>
							<summary class="holding-summary">
								<div class="holding-main">
									<div class="holding-title">
										<span class="name">{h.name}</span>
										{#if h.fund}<span class="tag">Fund</span>{/if}
										{#if h.overLimit}<span class="tag danger">Over limit</span>{/if}
										{#if h.reachedSteps > 0}<span class="tag strong">{h.reachedSteps} {h.reachedSteps === 1 ? 'step' : 'steps'} reached</span>{/if}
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
								<Bar parts={[{ share: basePct }, { share: levPct, tone: 'warn' }]} />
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
										{#if g.over_limit_eur && (toNumber(g.over_limit_eur) ?? 0) > 0}
											<p class="small">{formatEur(g.over_limit_eur)} above the company limit</p>
										{/if}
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

		{#if data.own.sales}
			<Sale report={data.own.sales} />
		{/if}

		{#if data.finance.policy}
			<Plan policy={data.finance.policy} {risk} {custodians} reserve={toNumber(guide?.money?.reserve?.have_eur)} />
		{/if}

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
	.chip { flex: none; }
	.chip, .legend {
		flex-wrap: wrap;
		white-space: normal;
	}
	.holdings, .holding-summary, .holding-body, .sub {
		grid-template-columns: minmax(0, 1fr);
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
