<script lang="ts">
	import { tick } from 'svelte';
	import { formatDay, formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import type { Idea } from '#lib/server/finance/ideas.js';
	import type { Depends, FinanceGuide, FinanceRisk, FinanceThemes, UnifiedHolding } from '#lib/server/overview/finance.js';
	import Bar from '#lib/ui/Bar.svelte';
	import { factsOf, holdingId, ideasOf, themeOf } from './holders.js';
	import PriceChart from './PriceChart.svelte';

	let { holdings, risk, guide, total, depends, themes, ideas, tryMix, open }: {
		holdings: UnifiedHolding[];
		risk: FinanceRisk | null;
		guide: FinanceGuide | null;
		total: string | null;
		depends: Depends | null;
		themes: FinanceThemes | null;
		/** Shows a theme in Try a mix. */
		tryMix: (theme: string) => void;
		ideas: Idea[];
		/** Unfolds what a link on this page names. */
		open: (href: string) => void;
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
	/** A single result opens. An `open` attribute would close each holding again when new data arrives. */
	async function unfoldOnly() {
		const only = reviewing && visible.length === 1 && holdingId(visible[0]!.name);
		await tick();
		if (only) (document.getElementById(only) as HTMLDetailsElement | null)!.open = true;
	}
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
					<input type="checkbox" bind:checked={reviewing} onchange={unfoldOnly} />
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
				<details class="holding" id={holdingId(h.name)} name="holding">
					<summary class="arrow">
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
						{const facts = $derived(factsOf(h, depends))}
						{const theme = $derived(themeOf(h, depends, themes))}
						{#if facts.length || theme}
							<div class="theme">
								{#each facts as fact (fact.key + fact.name)}<span class="tag fact">{fact.name}</span>{/each}
								{#if theme}<button type="button" class="button quiet" onclick={() => tryMix(theme.key)}>{theme.name} in past falls</button>{/if}
								{#each ideasOf(h, ideas, themes, depends) as idea (idea.id)}<a href="#idea-{idea.id}" onclick={() => open(`#idea-${idea.id}`)}>Your idea: {idea.name}</a>{/each}
							</div>
						{/if}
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
	/* With large text the amount goes below the name, so that a name never breaks inside a word. */
	summary {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0.0625rem 0.5rem;
		padding-block: 0.625rem;
		cursor: pointer;
	}
	summary::before {
		margin-right: 0;
	}
	.line, .tags {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0.25rem;
	}
	.name {
		flex: 1 1 4.5rem;
		min-width: 0;
	}
	.line, .bar {
		flex: 1 0 100%;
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
	.theme a {
		align-content: center;
		min-height: var(--target);
	}
	.theme {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
	}
	/* The Mac stores each name in small letters. */
	.fact {
		text-transform: capitalize;
	}
</style>
