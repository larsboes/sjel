<script lang="ts">
	import { formatDay, formatEur, toNumber } from '#lib/finance-format.js';
	import { deadline, DUTIES, STATES } from '#lib/tax-returns.js';
	import Bar from '#lib/ui/Bar.svelte';
	import FinanceHead from '#lib/ui/FinanceHead.svelte';

	let { data } = $props();

	const tax = $derived(data.finance?.tax_year ?? null);
	const returns = $derived(data.finance?.tax_returns?.returns ?? []);
	const DOCUMENTS: Record<string, string> = { missing: 'Missing', requested: 'Requested', have: 'Here' };
</script>

<div class="page" data-wide>
	<FinanceHead age={data.age} heading="Taxes" />

	{#if !data.finance}
		<section class="panel">
			<p class="muted">
				No finance snapshot yet. Push it from your Mac with <code>web/push-snapshots --finance</code>.
			</p>
		</section>
	{:else}
		<section class="block">
			<h2>Tax returns</h2>
			{#if !returns.length}
				<p class="panel muted">
					No years yet. Add them to <code>tax-returns.toml</code> beside the accounts file on the Mac.
				</p>
			{/if}
			<div class="years">
				{#each returns as item (item.year)}
					<article class="panel block" id="return-{item.year}">
						<div class="row tight">
							<h3>{item.year}</h3>
							<span class={['tag', { strong: item.state === 'ready' }]}>{STATES[item.state] ?? item.state}</span>
						</div>
						<p class={{ warn: item.duty === 'required' && (item.days_left ?? 0) < 0 }}>{deadline(item)}</p>
						{#if item.due}
							<p class="muted small">
								{DUTIES[item.duty] ?? ''}
								{#if item.duty === 'unknown'}A voluntary one has time until {formatDay(item.voluntary_until)}.{/if}
							</p>
						{/if}
						{#if item.next}<p><span class="muted small">Next</span><br />{item.next}</p>{/if}
						{#if item.documents.length}
							<h4>Documents <span class="count">{item.documents.length - item.missing} of {item.documents.length} here</span></h4>
							<ul class="rows" role="list">
								{#each item.documents as document, i (i)}
									<li class="row">
										<div>
											<span class="name">{document.name}</span>
											{#if document.from}<p class="muted small">{document.from}</p>{/if}
										</div>
										<span class={['tag', { danger: document.state === 'missing' }]}>{DOCUMENTS[document.state] ?? document.state}</span>
									</li>
								{/each}
							</ul>
						{/if}
					</article>
				{/each}
			</div>
		</section>

		{#if tax}
			<section class="panel block" id="allowance">
				<div class="row">
					<h2>Capital income {tax.year}</h2>
					{#if !tax.complete}<span class="tag danger">Incomplete</span>{/if}
				</div>
				<p class="muted small">
					Ordered {formatEur(tax.ordered_eur)}{tax.allowance_eur ? ` of ${formatEur(tax.allowance_eur)} allowance` : ''} · Used {formatEur(tax.used_eur)}
				</p>
				<ul class="rows" role="list">
					{#each tax.institutions as inst (inst.name)}
						{const orderNum = $derived(toNumber(inst.order_eur) ?? 0)}
						{const usedNum = $derived(toNumber(inst.used_eur) ?? 0)}
						{const pct = $derived(orderNum > 0 ? Math.min(100, Math.max(0, (usedNum / orderNum) * 100)) : 0)}
						<li class="rule-row">
							<div class="row tight">
								<span class="name">{inst.name}</span>
								<span class="facts number">
									{#if orderNum > 0}{formatEur(inst.used_eur)} / {formatEur(inst.order_eur)}{:else}No order{/if}
								</span>
							</div>
							{#if orderNum > 0}
								<Bar parts={[{ share: pct }]} />
							{/if}
							<p class="muted small">
								Interest {formatEur(inst.interest_eur)} · Dividends {formatEur(inst.dividends_eur)}
							</p>
						</li>
					{/each}
				</ul>
			</section>
		{/if}
	{/if}
</div>

<style>
	.page {
		display: grid;
		gap: 1.25rem;
	}
	.years {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(20rem, 100%), 1fr));
		gap: 1rem;
		align-items: start;
	}
	.rule-row {
		display: grid;
		gap: 0.25rem;
	}
	h4 {
		margin: 0.25rem 0 0;
		font-size: 0.9375rem;
	}
	.years .rows {
		margin: 0;
	}
	.warn {
		color: var(--warn);
		font-weight: 550;
	}
</style>
