<script lang="ts">
	import { tick, untrack } from 'svelte';
	import { pushState, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { formatDay, formatMonth, formatPct, formatWholeEur, toNumber } from '#lib/finance-format.js';
	import { monthName } from '#lib/life/scenario.js';
	import FinanceHead from '#lib/ui/FinanceHead.svelte';
	import Allocation from './Allocation.svelte';
	import BrokerNotice from './BrokerNotice.svelte';
	import BrokerTimeline from './BrokerTimeline.svelte';
	import Depends from './Depends.svelte';
	import Fold from './Fold.svelte';
	import Funding from './Funding.svelte';
	import { holdingId } from './holders.js';
	import Holdings from './Holdings.svelte';
	import Ideas from './Ideas.svelte';
	import Mix from './Mix.svelte';
	import Month from './Month.svelte';
	import Plan from './Plan.svelte';
	import Rules from './Rules.svelte';
	import Sale from './Sale.svelte';
	import Stress from './Stress.svelte';
	import ValueChart from './ValueChart.svelte';

	let { data } = $props();

	/** The share of an address, from 0 to 50 in steps of 5. */
	function shareOf(text: string | null) {
		const value = Number(text ?? 10);
		return Number.isInteger(value / 5) && value >= 0 && value <= 50 ? value : 10;
	}

	const finance = $derived(data.finance);
	const risk = $derived(finance?.risk ?? null);
	const themes = $derived(finance?.themes ?? null);
	const depends = $derived(finance?.allocation?.depends ?? null);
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
	const records = $derived([...(paused ? ['Mailbox paused'] : []), ...(review ? [`${unexplained} open`, ...(estimated ? [`${estimated} estimated`] : [])] : [])].join(' · '));
	const scenario = $derived(data.saved.find((s) => !s.archived));

	/** The answer of a part in a few words, so that most visits need no tap. */
	const mix = $derived.by(() => {
		const report = finance?.allocation;
		if (!report) return '';
		if ((toNumber(report.unmapped_pct) ?? 0) > 0) return `${formatPct(report.unmapped_pct)} without a class`;
		return report.drift_pp === null ? 'No target yet' : `${report.drift_pp} pp from your target`;
	});

	/** The holding of a company on this page. */
	function holdingLink(company: string): string | null {
		const holding = holdings.find((h) => h.name.toLowerCase() === company.toLowerCase());
		return holding ? `#${holdingId(holding.name)}` : null;
	}

	let list = $state<Holdings>();
	let board = $state<Ideas>();
	let chart = $state<BrokerTimeline>();
	/** The theme in Try a mix. It starts with the first idea that has one, and a saved idea does not change it. */
	let chosen = $state(page.url.searchParams.get('theme') ?? '');
	let share = $state(shareOf(page.url.searchParams.get('share')));
	const theme = $derived((themes?.themes.some((t) => t.key === chosen) && chosen) || (data.ideas.find((i) => i.state !== 'rejected' && themes?.themes.some((t) => t.key === i.theme))?.theme ?? ''));
	function tryMix(key: string) {
		chosen = key;
		// A step of its own, so Back returns to the idea or the holding.
		pushState(mixAddress('#mix-title'), page.state);
		const title = document.getElementById('mix-title');
		title?.scrollIntoView();
		title?.focus({ preventScroll: true });
	}
	/** The address keeps the mix, so a reload or a shared link shows the same one. Safari allows few changes in a row. */
	function mixAddress(place = location.hash) {
		const url = new URL(location.href);
		url.searchParams.set('theme', theme);
		url.searchParams.set('share', String(share));
		url.hash = place;
		return url;
	}
	let waiting: ReturnType<typeof setTimeout> | undefined;
	function keep() {
		clearTimeout(waiting);
		waiting = setTimeout(() => replaceState(mixAddress(), page.state), 500);
	}
	$effect(() => () => clearTimeout(waiting));
	/** Opens the folded part that holds a place on this page. */
	async function open(hash: string, scroll = false) {
		const id = decodeURIComponent(hash.slice(1));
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
	// Derived texts, because each refresh of the data brings a new address object with the same words.
	const hash = $derived(page.url.hash);
	const day = $derived(page.url.searchParams.get('day'));
	$effect(() => void open(hash, true));
	/** The search opens the form with this. The state goes away, so Back does not open the form again. */
	$effect(() => {
		if (!page.state.create) return;
		untrack(() => {
			board?.add();
			replaceState('', {});
		});
	});
	// A record names the day of its reading.
	$effect(() => {
		if (day) untrack(() => chart?.inspect(day));
	});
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
		</div>

		{#if depends}<Depends report={depends} {holdings} {open} />{/if}
		<Holdings bind:this={list} {holdings} {risk} guide={finance.guide} {total} {depends} {themes} ideas={data.ideas} {tryMix} {open} />
	{/if}

	<Ideas bind:this={board} ideas={data.ideas} {themes} {depends} {holdings} {tryMix} {open} />
	{#if themes}<Mix report={themes} bind:theme={() => theme, (key) => { chosen = key; keep(); }} bind:share={() => share, (value) => { share = value; keep(); }} />{/if}

	{#if finance && (data.own.month || finance.policy)}
		<Month finance={{ ...finance, month: data.own.month }} {custodians} />
	{/if}

	<section class="panel closer" aria-labelledby="closer-title">
		<h2 id="closer-title">Look closer</h2>
		{#if finance}
			{#if finance.allocation}
				<Fold id="allocation-title" name="Portfolio mix" answer={mix} warn={Boolean(data.planning.problem) || data.planning.value !== toNumber(finance.allocation.securities_eur)}>
					<Allocation report={finance.allocation} problem={data.planning.problem} value={data.planning.value} />
				</Fold>
			{/if}
			{#if decided}
				<Fold id="plan-title" name="Your plan" answer="Review by {formatDay(decided.review_by)}">
					<Plan {decided} />
				</Fold>
			{/if}
			{#if stress && risk}
				<Fold id="stress" name="If prices fall" warn={Boolean(tooDeep)}
					answer={tooDeep ? `−${formatPct(tooDeep.fall_pct)} is over your limit` : risk.crashes[0] ? `−${formatPct(risk.crashes[0].fall_pct)} would cost ${formatWholeEur(risk.crashes[0].loss_eur)}` : ''}>
					<Stress {risk} limit={decided?.tolerable_loss_eur ?? null} />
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
		{#if broker || data.history.length}
			<a class="records" href="/finance/investments/records">
				<span class="name">Records</span>
				{#if records}<span class={['small', paused ? 'warn' : 'muted']}>{records}</span>{/if}
			</a>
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
	/* A row like the parts above it, but it leads to a page. */
	.records {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.5625rem;
		min-height: 2.75rem;
		padding-block: 0.6875rem;
		border-top: 1px solid var(--line);
		color: inherit;
		text-decoration: none;
	}
	.records .name {
		flex: 1 0 auto;
	}
	.records::after {
		content: '›';
		color: var(--muted);
	}
	.records .warn {
		color: var(--warn);
	}
	@media (width >= 75rem) {
		.answers {
			display: grid;
			grid-template-columns: minmax(0, 1.5fr) minmax(0, 1fr);
			align-items: start;
		}
	}
</style>
