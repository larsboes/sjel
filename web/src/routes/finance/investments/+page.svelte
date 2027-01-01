<script lang="ts">
	import { tick } from 'svelte';
	import { page } from '$app/state';
	import { formatDay, formatEur, formatMonth, formatPct, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import { monthName } from '#lib/life/scenario.js';
	import FinanceHead from '#lib/ui/FinanceHead.svelte';
	import Allocation from './Allocation.svelte';
	import BrokerNotice from './BrokerNotice.svelte';
	import BrokerTimeline from './BrokerTimeline.svelte';
	import Fold from './Fold.svelte';
	import Funding from './Funding.svelte';
	import Holdings from './Holdings.svelte';
	import Month from './Month.svelte';
	import Performance from './Performance.svelte';
	import Plan from './Plan.svelte';
	import Rules from './Rules.svelte';
	import Sale from './Sale.svelte';
	import Statements from './Statements.svelte';
	import Stress from './Stress.svelte';
	import ValueChart from './ValueChart.svelte';

	let { data } = $props();

	const finance = $derived(data.finance);
	const risk = $derived(finance?.risk ?? null);
	const broker = $derived(finance?.broker_returns ?? null);
	const holdings = $derived(data.holdings);
	const missing = $derived(finance?.net_worth?.securities?.missing ?? []);
	const total = $derived(risk?.securities_eur ?? finance?.net_worth?.by_kind.find((k) => k.kind === 'securities')?.total_eur ?? null);
	/** Whether the broker itself has a history to open the page with. */
	const charted = $derived(Boolean(broker && (broker.portfolio.length || broker.points.length || broker.estimates?.values.length)));

	const custodians = $derived([
		...new Set(
			(finance?.net_worth?.accounts ?? [])
				.filter((a) => a.kind === 'securities' && a.value_eur !== null)
				.map((a) => a.institution ?? a.name)
		)
	]);

	const decided = $derived(finance?.policy?.decided ?? null);
	const tooDeep = $derived(decided && risk?.crashes.find((c) => (toNumber(c.loss_eur) ?? 0) > (toNumber(decided.tolerable_loss_eur) ?? Infinity)));
	const stress = $derived(Boolean(risk && (risk.crashes.length || risk.single_falls.length || risk.derivatives.length)));
	const review = $derived(broker?.reconciliation ?? null);
	const unexplained = $derived(review?.changes.filter((p) => p.remaining !== 0).length ?? 0);
	const estimated = $derived(review?.changes.filter((p) => p.interest !== 0).length ?? 0);
	const paused = $derived(['check', 'safari', 'login'].includes(broker?.statements?.state ?? ''));
	const scenario = $derived(data.saved.find((s) => !s.archived));

	/** The answer of a part in a few words, so that most visits need no tap. */
	const mix = $derived.by(() => {
		const report = finance?.allocation;
		if (!report) return '';
		if (data.planning.problem || data.planning.value !== toNumber(report.securities_eur)) return 'Cannot say';
		if ((toNumber(report.unmapped_pct) ?? 0) > 0) return `${formatPct(report.unmapped_pct)} without a class`;
		return report.drift_pp === null ? 'No target yet' : `${report.drift_pp} pp from your target`;
	});

	/** The holding of a company on this page. */
	function holdingLink(company: string): string | null {
		const i = holdings.findIndex((h) => h.name.toLowerCase() === company.toLowerCase());
		return i < 0 ? null : `#holding-${i}`;
	}

	let list = $state<Holdings>();
	let chart = $state<BrokerTimeline>();
	/** Opens the folded part that holds a place on this page. */
	async function open(hash: string, scroll = false) {
		const id = hash.slice(1);
		if (!hash.startsWith('#') || !id) return;
		if (id.startsWith('holding-') && !document.getElementById(id)) {
			list?.showAll();
			await tick();
			scroll = true;
		}
		const goal = document.getElementById(id);
		const fold = goal?.closest('details');
		if (fold) fold.open = true;
		if (scroll) goal?.scrollIntoView();
	}
	// A link from Life or from the overview names a part.
	$effect(() => void open(page.url.hash, true));
</script>

<div class="inv-page" data-wide>
	<FinanceHead age={data.age.state === 'missing' ? undefined : data.age} heading="Investments" />

	{#if !finance}
		<section class="panel">
			<p class="muted">
				No finance snapshot yet. Push it from your Mac with <code>web/push-snapshots --finance</code>.
			</p>
		</section>
	{:else}
		<div class="answers">
			<div class="value">
				{#if charted && broker}
					<BrokerTimeline bind:this={chart} report={broker} />
				{:else if data.history.length}
					<ValueChart history={data.history} {missing} lead />
				{/if}
				{#if broker && !charted}<BrokerNotice report={broker} />{/if}
			</div>
			{#if data.own.rules}
				<Rules report={data.own.rules} {holdingLink} {open} mix={Boolean(finance.allocation)} plan={Boolean(decided)} />
			{/if}
			{#if data.own.month || finance.policy}
				<Month finance={{ ...finance, month: data.own.month }} {custodians} />
			{/if}
		</div>

		<Holdings bind:this={list} {holdings} {risk} guide={finance.guide} {total} />
	{/if}

	<section class="panel closer" aria-labelledby="closer-title">
		<h2 id="closer-title">Look closer</h2>
		{#if finance}
			{#if finance.allocation}
				<Fold id="allocation-title" name="Portfolio mix" answer={mix} warn={mix === 'Cannot say'}>
					<Allocation report={finance.allocation} problem={data.planning.problem} value={data.planning.value} />
				</Fold>
			{/if}
			{#if decided}
				<Fold id="plan-title" name="Your plan" answer="Review by {formatDay(decided.review_by)}">
					<Plan {decided} {risk} />
				</Fold>
			{/if}
			{#if stress && risk}
				<Fold id="stress" name="If prices fall" warn={Boolean(tooDeep)}
					answer={tooDeep ? `−${formatPct(tooDeep.fall_pct)} is over your limit` : risk.crashes[0] ? `−${formatPct(risk.crashes[0].fall_pct)} would cost ${formatWholeEur(risk.crashes[0].loss_eur)}` : ''}>
					<Stress {risk} />
				</Fold>
			{/if}
			{#if data.own.sales}
				<Fold id="sale" name="What a sale would mean" answer={data.own.sales.problem ? 'Cannot say' : 'Tax and mix'} warn={Boolean(data.own.sales.problem)}>
					<Sale report={data.own.sales} />
				</Fold>
			{/if}
		{/if}
		<Fold id="funding" name="Plan for your goals"
			answer={!scenario ? 'Compare scenarios' : scenario.firstGap === null ? `${formatWholeEur(scenario.last)} left in ${formatMonth(monthName(scenario.end))}` : `First gap in ${formatMonth(monthName(scenario.firstGap))}`}>
			<Funding report={broker} plan={data.planning} saved={data.saved} history={data.history} />
		</Fold>
		{#if broker}
			<Fold id="performance" name="Funding and performance" answer="Deposits, fees, taxes">
				<Performance report={broker} />
			</Fold>
			{#if review || broker.statements}
				<Fold id="statements" name="Statements and funding" warn={paused}
					answer={[...(paused ? ['Mailbox paused'] : []), ...(review ? [`${unexplained} open`, ...(estimated ? [`${estimated} estimated`] : [])] : [])].join(' · ')}>
					<Statements {review} statements={broker.statements} inspect={(day) => chart?.inspect(day)} />
				</Fold>
			{/if}
		{/if}
		{#if charted && data.history.length}
			<Fold id="history" name="All securities accounts" answer={formatEur(data.history.at(-1)!.value_eur)}>
				<ValueChart history={data.history} {missing} />
			</Fold>
		{/if}
	</section>
</div>

<style>
	/* Columns, not grids: WebKit needs seconds to lay out the plan's fields in six grids inside each other. */
	.inv-page,
	.answers {
		display: flex;
		flex-direction: column;
		gap: 1.25rem;
	}
	.inv-page > :global(*),
	.answers > :global(*) {
		min-width: 0;
	}
	/* With large text, a range choice scrolls inside its card. */
	.inv-page :global(.segments) {
		max-width: 100%;
		overflow-x: auto;
	}
	.value:empty {
		display: none;
	}
	h2 {
		margin-bottom: 0.625rem;
	}
	@media (width >= 75rem) {
		.answers {
			display: grid;
			grid-template-columns: minmax(0, 1.5fr) minmax(0, 1fr);
			grid-template-rows: auto 1fr;
			align-items: start;
		}
		.value {
			grid-row: 1 / span 2;
		}
	}
</style>
