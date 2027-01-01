<script lang="ts">
	import { formatDay, formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import type { FinanceGuide, FinanceRisk, UnifiedHolding } from '#lib/server/overview/finance.js';
	import Bar from '#lib/ui/Bar.svelte';
	import PriceChart from './PriceChart.svelte';

	let { holdings, risk, guide, total }: {
		holdings: UnifiedHolding[];
		risk: FinanceRisk | null;
		guide: FinanceGuide | null;
		total: string | null;
	} = $props();

	/** What a phone shows at a glance. One more is not worth a button. */
	const SHORT = 5;
	const review = $derived(holdings.filter((h) => h.overLimit || h.reachedSteps > 0));
	let reviewing = $state(false);
	let everything = $state(false);
	const short = $derived(holdings.filter((h, i) => i < SHORT || review.includes(h)));
	const visible = $derived(reviewing && review.length ? review : everything || short.length >= holdings.length - 1 ? holdings : short);
	const maxExposure = $derived(
		Math.max(1, ...holdings.map((h) => toNumber(h.exposureEur) ?? toNumber(h.valueEur) ?? 0))
	);
	const hasLeverage = $derived(visible.some((h) => h.leveragedExtra > 0));

	const about = $derived([
		...(risk?.as_of ? [formatDay(risk.as_of)] : []),
		...(risk?.effective_holdings ? [`Spread like ${risk.effective_holdings} equal ones`] : []),
		...(guide?.limit_pct ? [`At most ${guide.limit_pct}% in one company`] : []),
		...(!guide ? ['Price steps unavailable'] : guide.as_of !== risk?.as_of ? [`Price steps of ${formatDay(guide.as_of)}`] : [])
	]);

	/** A link can lead to a holding that is not in the short list. */
	export function showAll() {
		everything = true;
		reviewing = false;
	}

	function stepState(state: string, reached: boolean | null): string {
		if (reached === true) return `Reached · ${state === 'decided' ? 'decided' : 'proposal'}`;
		if (state === 'proposed') return 'Proposal';
		if (state === 'decided') return 'Decided';
		return 'Done';
	}
</script>

<section class="panel block" aria-labelledby="holdings-title">
	<div class="row tight">
		<h2 id="holdings-title">Holdings <span class="count">{visible.length < holdings.length ? `${visible.length} of ` : ''}{holdings.length}</span></h2>
		<strong class="number">{formatEur(total)}</strong>
	</div>
	<p class="muted small">
		{about.join(' · ')}
	</p>
	{#if review.length || hasLeverage}
		<div class="tools">
			{#if review.length}
				<label class="chip">
					<input type="checkbox" bind:checked={reviewing} />
					Over limit or step reached <span class="number">{review.length}</span>
				</label>
			{/if}
			{#if hasLeverage}
				<span class="small muted"><span class="swatch"></span>Extra from leverage</span>
			{/if}
		</div>
	{/if}

	{#if !holdings.length}
		<p class="empty">No positions yet.</p>
	{:else}
		<div class="holdings">
			{#each visible as h (h.name)}
				{const baseVal = $derived(Math.max(0, (toNumber(h.exposureEur) ?? toNumber(h.valueEur) ?? 0) - h.leveragedExtra))}
				{const basePct = $derived((baseVal / maxExposure) * 100)}
				{const levPct = $derived((h.leveragedExtra / maxExposure) * 100)}
				<details class="holding" id="holding-{holdings.indexOf(h)}" name="holding" open={reviewing && visible.length === 1}>
					<summary>
						<span class="name">{h.name}</span>
						<strong class="number">{formatEur(h.exposureEur ?? h.valueEur)}</strong>
						<span class="line">
							<span class="facts">
								<span>{formatPct(h.exposurePct ?? h.sharePct)}</span>
								{#if h.fund}<span>Fund</span>{/if}
								{#if h.gainEur != null}<span>{formatEur(h.gainEur, true)}</span>{/if}
							</span>
							<span class="tags">
								{#if h.overLimit}<span class="tag danger">Over limit</span>{/if}
								{#if h.reachedSteps > 0}<span class="tag strong">{h.reachedSteps} {h.reachedSteps === 1 ? 'step' : 'steps'} reached</span>{/if}
							</span>
						</span>
						<span class="bar"><Bar parts={[{ share: basePct }, { share: levPct, tone: 'warn' }]} /></span>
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
		{#if !reviewing && visible.length < holdings.length}
			<div><button type="button" class="button" onclick={() => (everything = true)}>Show all {holdings.length}</button></div>
		{/if}
	{/if}
</section>

<style>
	.tools {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem 1rem;
	}
	.chip {
		flex-wrap: wrap;
		white-space: normal;
	}
	.holdings, .holding-body, .sub {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
	}
	.swatch {
		display: inline-block;
		width: 0.625rem;
		height: 0.625rem;
		margin-right: 0.375rem;
		border-radius: 2px;
		background: var(--warn);
	}
	.holding {
		scroll-margin-top: 1rem;
	}
	.holding + .holding {
		border-top: 1px solid var(--line);
	}
	summary {
		display: grid;
		grid-template-columns: minmax(0, 1fr) auto;
		align-items: baseline;
		gap: 0.0625rem 1rem;
		padding-block: 0.625rem;
		cursor: pointer;
	}
	summary::before {
		display: none;
	}
	.line, .tags {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0.25rem;
	}
	.line, .bar {
		grid-column: 1 / -1;
	}
	.bar {
		padding-top: 0.25rem;
	}
	.holding-body {
		gap: 1rem;
		padding: 0 0 1rem;
	}
	.sub {
		gap: 0.5rem;
	}
</style>
