<script lang="ts">
	import { formatEur, formatPct, toNumber } from '#lib/finance-format.js';
	import type { FinanceRisk } from '#lib/server/overview/finance.js';

	let { risk, limit }: { risk: FinanceRisk; /** The loss that the owner accepts, in euros. */ limit: string | null } = $props();
	const most = $derived(toNumber(limit));
</script>

<p class="muted small">A simple model of what you hold, not a forecast.</p>
<div class="grid">
	{#if risk.crashes.length}
		<section class="block">
			<h3>If everything falls</h3>
			<ul class="rows" role="list">
				{#each risk.crashes as c (c.fall_pct)}
					<li class="row">
						<div>
							<span class="name">−{formatPct(c.fall_pct)}</span>
							{#if most !== null && (toNumber(c.loss_eur) ?? 0) > most}<span class="tag danger">Over your limit</span>{/if}
							{#if c.knocked_out.length}<p class="muted small">Knocked out: {c.knocked_out.join(', ')}</p>{/if}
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
		<section class="block">
			<h3>If one company falls</h3>
			<ul class="rows" role="list">
				{#each risk.single_falls as f (f.name + f.fall_pct)}
					<li class="row">
						<div>
							<span class="name">{f.name} −{formatPct(f.fall_pct)}</span>
							{#if f.knocked_out.length}<p class="muted small">Knocked out: {f.knocked_out.join(', ')}</p>{/if}
						</div>
						<span class="facts number">
							<span>Loss {formatEur(f.loss_eur)}</span>
							<strong>{formatPct(f.loss_pct)} of net worth</strong>
						</span>
					</li>
				{/each}
			</ul>
		</section>
	{/if}
	{#if risk.derivatives.length}
		<section class="block">
			<h3>Leveraged certificates</h3>
			<ul class="rows" role="list">
				{#each risk.derivatives as d (d.isin)}
					<li class="row">
						<div>
							<span class="name">{d.name}</span>
							<p class="muted small">Knocked out when {d.company} falls {formatPct(d.knock_out_fall_pct)}{d.stale ? ' · stale data' : ''}</p>
						</div>
						<span class="facts number">
							<span>{d.leverage}×</span>
							<span>Value {formatEur(d.value_eur)}</span>
							<strong>Counts as {formatEur(d.exposure_eur)}</strong>
						</span>
					</li>
				{/each}
			</ul>
		</section>
	{/if}
</div>

<style>
	.grid {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(18rem, 100%), 1fr));
		gap: 1rem 2rem;
	}
</style>
