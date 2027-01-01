<script lang="ts">
	import { formatDay } from '#lib/finance-format.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';

	/** What went wrong with the last broker readings. Nothing when all is well. */
	let { report }: { report: BrokerReturns } = $props();
	const daily = $derived(report.daily);
</script>

{#if daily && daily.state !== 'saved'}
	<p class="small">
		{daily.stage === 'prices' ? 'Snapshot saved. Price history paused' : daily.stage === 'chart' ? 'Snapshot saved. Scalable chart refresh paused' : 'Daily snapshot paused'} · {formatDay(daily.day)}.
		{#if daily.state === 'login'}
			Run <code>sc login --local-read-only</code> on the Mac.
		{:else}
			Check <code>finance/finance broker-daily</code> on the Mac.
		{/if}
	</p>
{/if}
{#if report.rejected_days.length}
	<p class="small">Skipped {report.rejected_days.length} broker {report.rejected_days.length === 1 ? 'reading' : 'readings'}, most recently {formatDay(report.rejected_days.at(-1))}. Check the export, cash, positions and pending orders on the Mac.</p>
{/if}
