<script lang="ts">
	import { formatPct, toNumber } from '#lib/finance-format.js';
	import type { Depends, UnifiedHolding } from '#lib/server/overview/finance.js';
	import Bar from '#lib/ui/Bar.svelte';
	import { holders } from './holders.js';

	/** The sectors, regions and currencies that carry the securities. A row opens the holdings behind it. */
	let { report, holdings, open: show }: { report: Depends; holdings: UnifiedHolding[]; /** Unfolds the holding that a link names. */ open: (href: string) => void } = $props();
	const SHORT = 5;
	const groups = $derived(
		([['sector', 'Sectors'], ['region', 'Regions'], ['currency', 'Currencies']] as const).map(([key, name]) => {
			const { rows, unknown_pct } = report[key];
			return { key, name, rows, open: (toNumber(unknown_pct) ?? 0) > 0 ? formatPct(unknown_pct) : '', none: !rows.length };
		})
	);
	const shown = $derived(groups.filter((g) => !g.none));
	const silent = $derived(groups.filter((g) => g.none).map((g) => g.name.toLowerCase()));
	const most = $derived(Math.max(1, ...shown.flatMap((g) => g.rows.map((r) => toNumber(r.exposure_pct) ?? 0))));
</script>

{#snippet list(rows: Depends['sector']['rows'], key: keyof Depends)}
	<ul role="list" class={{ places: key === 'region' }}>
		{#each rows as row (row.name)}
			<li>
				<details name="depends">
					<summary class="arrow">
						<span class="label">{row.name}</span>
						<span class="number">{formatPct(row.exposure_pct)}</span>
						<Bar parts={[{ share: ((toNumber(row.exposure_pct) ?? 0) / most) * 100 }]} />
					</summary>
					<ul class="behind small" role="list">
						{#each holders(row.isins, holdings) as h (h.href)}
							<li><a href={h.href} onclick={() => show(h.href)}>{h.name}</a>{#if h.pct}<span class="number muted">{formatPct(h.pct)}</span>{/if}</li>
						{/each}
					</ul>
				</details>
			</li>
		{/each}
	</ul>
{/snippet}

<section class="panel block" aria-labelledby="depends-title">
	<h2 id="depends-title">What I depend on</h2>
	{#if shown.length}
		<p class="muted small">Percent of your securities, with leverage</p>
		<div class="groups">
			{#each shown as group (group.key)}
				<div class="group">
					<div class="row tight">
						<h3>{group.name}</h3>
						{#if group.open}<span class="small warn">{group.open} not described</span>{/if}
					</div>
					{@render list(group.rows.slice(0, SHORT), group.key)}
					{#if group.rows.length > SHORT}
						<details>
							<summary class="small more">{group.rows.length - SHORT} more</summary>
							{@render list(group.rows.slice(SHORT), group.key)}
						</details>
					{/if}
				</div>
			{/each}
		</div>
	{/if}
	{#if silent.length}
		<p class="small muted">No {new Intl.ListFormat('en-GB', { type: 'disjunction' }).format(silent)} yet. They come from the facts about your securities. You accept these on the Mac, in Finance under Overview.</p>
	{/if}
</section>

<style>
	.groups {
		display: flex;
		flex-wrap: wrap;
		gap: 1.25rem 2.5rem;
	}
	.group {
		flex: 1 1 14rem;
		min-width: 0;
	}
	ul {
		margin-top: 0.25rem;
	}
	/* The whole row opens. With large text the percentage goes below the name. */
	li summary {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.1875rem 0.5rem;
		padding-block: 0.375rem;
		cursor: pointer;
	}
	li summary::before {
		margin-right: 0;
	}
	li summary > :global(svg) {
		flex: 1 0 100%;
	}
	.behind {
		margin: 0 0 0.5rem;
		padding-inline-start: 0.75rem;
		border-inline-start: 2px solid var(--line);
	}
	.behind li {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
		min-height: var(--target);
	}
	.label {
		flex: 1 1 4.5rem;
		min-width: 0;
		overflow-wrap: break-word;
	}
	.label::first-letter {
		text-transform: uppercase;
	}
	/* The Mac stores each name in small letters. */
	.places .label {
		text-transform: capitalize;
	}
	.warn {
		color: var(--warn);
	}
	.more {
		min-height: var(--target);
		align-content: center;
		cursor: pointer;
	}
</style>
