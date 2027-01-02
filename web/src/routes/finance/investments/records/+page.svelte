<script lang="ts">
	import FinanceHead from '#lib/ui/FinanceHead.svelte';
	import Performance from '../Performance.svelte';
	import Statements from '../Statements.svelte';
	import ValueChart from '../ValueChart.svelte';

	/** Where the figures of Investments come from. */
	let { data } = $props();
	const review = $derived(data.broker?.reconciliation ?? null);
	const statements = $derived(data.broker?.statements ?? null);
</script>

<div class="records" data-wide>
	<FinanceHead age={data.age.state === 'missing' ? undefined : data.age} heading="Investment records" back={{ href: '/finance/investments#closer-title', label: 'Investments' }} />
	{#if review || statements}
		<section id="statements" class="panel block" aria-labelledby="statements-title">
			<h2 id="statements-title">Statements and funding</h2>
			<Statements {review} {statements} />
		</section>
	{/if}
	{#if data.broker}
		<section id="performance" class="panel block" aria-labelledby="performance-title">
			<h2 id="performance-title">Funding and performance</h2>
			<Performance report={data.broker} />
		</section>
	{/if}
	{#if data.history.length}
		<section id="history" class="panel block" aria-labelledby="history-title">
			<h2 id="history-title">All securities accounts</h2>
			<ValueChart history={data.history} missing={data.missing} />
		</section>
	{/if}
	{#if !data.broker && !data.history.length}
		<p class="empty">No records yet. Push them from your Mac with <code>web/push-snapshots --finance</code>.</p>
	{/if}
</div>

<style>
	/* A column, not a grid, as in Investments. */
	.records {
		display: flex;
		flex-direction: column;
		gap: 1.25rem;
	}
	.records > :global(*) {
		min-width: 0;
	}
	section {
		scroll-margin-top: 1rem;
	}
	.records :global(.segments) {
		max-width: 100%;
		overflow-x: auto;
	}
</style>
