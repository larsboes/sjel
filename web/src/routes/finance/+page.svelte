<script lang="ts">
	import {
		decisionTimeLeft,
		formatDay,
		formatEur,
		formatMonth,
		formatPct,
		kindLabel,
		toNumber
	} from '#lib/finance-format.js';
	import FinanceHead from '#lib/ui/FinanceHead.svelte';

	let { data } = $props();

	const netWorth = $derived(data.finance?.net_worth ?? null);
	const risk = $derived(data.finance?.risk ?? null);
	const guide = $derived(data.finance?.guide ?? null);
	const tax = $derived(data.finance?.tax_year ?? null);
	const plan = $derived(data.finance?.plan ?? null);
	const overview = $derived(data.finance?.overview ?? null);

	const kindParts = $derived.by(() => {
		if (!netWorth) return [];
		const palette: Record<string, string> = {
			cash: 'var(--accent-soft)',
			savings: 'color-mix(in oklab, var(--accent) 55%, transparent)',
			securities: 'var(--accent)'
		};
		const items = netWorth.by_kind
			.map((k) => ({ ...k, num: Math.max(0, toNumber(k.total_eur) ?? 0), color: palette[k.kind] ?? 'var(--fill-strong)' }))
			.filter((k) => k.num > 0);
		const total = items.reduce((sum, k) => sum + k.num, 0);
		return total > 0 ? items.map((k) => ({ ...k, widthPct: (k.num / total) * 100 })) : [];
	});

	const nextItems = $derived.by(() => {
		const items: { text: string; detail?: string; warn: boolean; href: string }[] = [];
		for (const pos of guide?.positions ?? []) {
			for (const step of pos.steps) {
				if (step.reached === true) {
					const cond = step.when === 'above' ? `At ${formatEur(step.price_eur)}` : `Week closes below ${formatEur(step.price_eur)}`;
					const action = step.quantity ? `Sell ${step.quantity}` : (step.note ?? 'Decide');
					items.push({
						text: `${pos.name}: ${cond}. ${action}?`,
						warn: true,
						href: '/finance/investments'
					});
				}
			}
		}
		if (guide?.money?.bills_exceed_keep) {
			items.push({ text: 'Open card bills are higher than the money kept for them.', warn: true, href: '#rules' });
		}
		const openDecisions = [...(plan?.decisions ?? [])]
			.filter((d) => d.state === 'open')
			.sort((a, b) => (a.due ?? '9999').localeCompare(b.due ?? '9999'));
		for (const d of openDecisions) {
			items.push({
				text: d.title,
				detail: decisionTimeLeft(d.days_left, d.due),
				warn: (d.days_left ?? 0) < 0,
				href: '#decisions'
			});
		}
		const unassigned = toNumber(tax?.unassigned_eur);
		if (unassigned != null && unassigned < 0) {
			items.push({
				text: `Exemption orders are too high by ${formatEur(Math.abs(unassigned))}.`,
				warn: true,
				href: '#taxes'
			});
		}
		for (const gap of netWorth?.gaps ?? []) {
			items.push({ text: gap.text, warn: true, href: '#accounts' });
		}
		for (const gap of tax?.gaps ?? []) {
			if (gap.institution != null || unassigned == null || unassigned >= 0) {
				items.push({ text: gap.text, warn: true, href: '#taxes' });
			}
		}
		return items;
	});

	const accountGroups = $derived.by(() => {
		if (!netWorth) return [];
		const groups: { institution: string; accounts: typeof netWorth.accounts }[] = [];
		for (const account of netWorth.accounts) {
			const name = account.institution ?? 'Other accounts';
			let group = groups.find((g) => g.institution === name);
			if (!group) {
				group = { institution: name, accounts: [] };
				groups.push(group);
			}
			group.accounts.push(account);
		}
		return [
			...groups.filter((g) => g.institution !== 'Other accounts'),
			...groups.filter((g) => g.institution === 'Other accounts')
		];
	});

	const openDecisions = $derived(
		[...(plan?.decisions ?? [])]
			.filter((d) => d.state === 'open')
			.sort((a, b) => (a.due ?? '9999').localeCompare(b.due ?? '9999'))
	);

	const largestCompany = $derived.by(() => {
		const nonFunds = (risk?.companies ?? []).filter((c) => !c.fund);
		if (!nonFunds.length) return null;
		return [...nonFunds].sort((a, b) => (toNumber(b.exposure_eur) ?? 0) - (toNumber(a.exposure_eur) ?? 0))[0] ?? null;
	});

	const maxCategory = $derived(
		Math.max(0, ...(overview?.categories ?? []).map((c) => toNumber(c.total) ?? 0))
	);
</script>

<div class="finance-page" data-wide>
	<FinanceHead age={data.age} />

	{#if !data.finance}
		<section class="panel empty-state">
			<h2>No finance snapshot yet</h2>
			<p class="muted">
				Push the read-only finance snapshot from your Mac with <code>web/push-snapshots --finance</code>.
				File imports and ledger edits stay in the native Mac app.
			</p>
		</section>
	{:else}
		<div class="grid-top">
			{#if netWorth}
				<section class="panel hero">
					<div class="hero-head">
						<div>
							<p class="muted small">Net worth</p>
							<p class="hero-value number">{formatEur(netWorth.total_eur)}</p>
						</div>
						{#if !netWorth.complete}
							<span class="tag danger">Incomplete</span>
						{/if}
					</div>
					<p class="muted small">
						As of {formatDay(netWorth.as_of)}{netWorth.complete ? '' : '. Some data is old or missing.'}
					</p>
					<div class="metrics">
						<div>
							<span class="metric-value number">{formatEur(netWorth.assets_eur)}</span>
							<span class="muted small">Assets</span>
						</div>
						<div>
							<span class="metric-value number">{formatEur(netWorth.debts_eur)}</span>
							<span class="muted small">Debts</span>
						</div>
						{#if guide?.money}
							<div>
								<span class="metric-value number">{guide.money.free_eur ? formatEur(guide.money.free_eur) : 'No rule'}</span>
								<span class="muted small">Free to invest</span>
							</div>
						{/if}
					</div>
					{#if kindParts.length}
						<div class="stacked-bar" aria-hidden="true">
							{#each kindParts as part (part.kind)}
								<div class="bar-seg" style="width: {part.widthPct}%; background: {part.color};"></div>
							{/each}
						</div>
						<ul class="legend-rows" role="list">
							{#each netWorth.by_kind as kind (kind.kind)}
								<li class="row">
									<span class="small">{kindLabel(kind.kind)}</span>
									<span class="facts">
										<span>{formatPct(kind.share_pct)}</span>
										<strong class="number">{formatEur(kind.total_eur)}</strong>
									</span>
								</li>
							{/each}
						</ul>
					{/if}
				</section>
			{/if}

			<div class="side-stack">
				<div class="stat-tiles">
					<a class="panel tile" href="/finance/investments">
						<span class="tile-value number">{largestCompany ? formatPct(largestCompany.exposure_pct) : '–'}</span>
						<span class="muted small">Largest company</span>
						{#if largestCompany}<span class="muted small">{largestCompany.name}</span>{/if}
					</a>
					<a class="panel tile" href="#taxes">
						<span class="tile-value number">{tax ? formatEur(tax.used_eur) : '–'}</span>
						<span class="muted small">Exemption used</span>
						{#if tax}<span class="muted small">of {formatEur(tax.ordered_eur)} ordered</span>{/if}
					</a>
				</div>

				<section class="panel block">
					<h2>Next <span class="count">{nextItems.length}</span></h2>
					{#if nextItems.length}
						<ul class="rows" role="list">
							{#each nextItems as item, i (i)}
								<li class="row opens">
									<a class="name" href={item.href}>{item.text}</a>
									{#if item.detail}
										<span class="facts">
											<span class={{ warn: item.warn }}>{item.detail}</span>
										</span>
									{/if}
								</li>
							{/each}
						</ul>
					{:else}
						<p class="muted small">No open decisions and no stale accounts.</p>
					{/if}
				</section>
			</div>
		</div>

		<div class="grid-two">
			{#if guide?.money || guide?.limit_pct}
				<section class="panel block" id="rules">
					<h2>Investment rules</h2>
					{#if guide.money?.reserve}
						{const r = $derived(guide.money.reserve)}
						{const pct = $derived(Math.min(100, Math.max(0, ((toNumber(r.have_eur) ?? 0) / Math.max(1, toNumber(r.target_eur) ?? 1)) * 100)))}
						<div class="rule-row">
							<div class="row">
								<span class="small"><strong>Emergency reserve</strong> · {r.account}</span>
								<span class="facts number">{formatEur(r.have_eur)} of {formatEur(r.target_eur)}</span>
							</div>
							<div class="track"><div class="fill" style="width: {pct}%;"></div></div>
							{#if (toNumber(r.missing_eur) ?? 0) > 0}
								<p class="muted small">{formatEur(r.missing_eur)} missing</p>
							{/if}
						</div>
					{/if}
					{#if guide.money?.keep}
						{const k = $derived(guide.money.keep)}
						{const pct = $derived(Math.min(100, Math.max(0, ((toNumber(k.have_eur) ?? 0) / Math.max(1, toNumber(k.target_eur) ?? 1)) * 100)))}
						<div class="rule-row">
							<div class="row">
								<span class="small"><strong>Kept for card bills</strong> · {k.account}</span>
								<span class="facts number">{formatEur(k.have_eur)} of {formatEur(k.target_eur)}</span>
							</div>
							<div class="track"><div class="fill" style="width: {pct}%;"></div></div>
						</div>
					{/if}
					{#if guide.money}
						<div class="row">
							<span class="small">Open card bills</span>
							<span class="facts number">{formatEur(guide.money.bills_eur)}</span>
						</div>
					{/if}
					{#if guide.limit_pct}
						<div class="row">
							<span class="small">Limit per company (with leverage)</span>
							<span class="facts number">{guide.limit_pct}%</span>
						</div>
					{/if}
				</section>
			{/if}

			{#if tax}
				<section class="panel block" id="taxes">
					<div class="row">
						<h2>Taxes {tax.year}</h2>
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
								<div class="row">
									<span class="name">{inst.name}</span>
									<span class="facts number">
										{#if orderNum > 0}{formatEur(inst.used_eur)} / {formatEur(inst.order_eur)}{:else}No order{/if}
									</span>
								</div>
								{#if orderNum > 0}
									<div class="track"><div class="fill" style="width: {pct}%;"></div></div>
								{/if}
								<p class="muted small">
									Interest {formatEur(inst.interest_eur)} · Dividends {formatEur(inst.dividends_eur)}
								</p>
							</li>
						{/each}
					</ul>
				</section>
			{/if}
		</div>

		{#if openDecisions.length}
			<section class="block" id="decisions">
				<h2>Open decisions <span class="count">{openDecisions.length}</span></h2>
				<div class="grid-two">
					{#each openDecisions as d (d.id)}
						<article class="panel block">
							<div class="row">
								<h3>{d.title}</h3>
								<span class={['tag', { danger: (d.days_left ?? 0) < 0 }]}>{decisionTimeLeft(d.days_left, d.due)}</span>
							</div>
							{#if d.choice}<p class="small">Current choice: <strong>{d.choice}</strong></p>{/if}
							{#if d.options.length}
								<div class="options">
									{#each d.options as opt (opt.name)}
										<div class={['option', { recommended: opt.recommended }]}>
											<div class="row">
												<strong>{opt.name}</strong>
												{#if opt.recommended}<span class="tag strong">Recommended</span>{/if}
											</div>
											{#if opt.pros.length}
												<ul class="muted small" role="list">
													{#each opt.pros as pro, i (i)}<li>+ {pro}</li>{/each}
												</ul>
											{/if}
											{#if opt.cons.length}
												<ul class="muted small" role="list">
													{#each opt.cons as con, i (i)}<li>− {con}</li>{/each}
												</ul>
											{/if}
										</div>
									{/each}
								</div>
							{/if}
						</article>
					{/each}
				</div>
			</section>
		{/if}

		<div class="grid-two">
			{#if accountGroups.length}
				<section class="panel block" id="accounts">
					<h2>Accounts</h2>
					{#each accountGroups as group (group.institution)}
						<h3 class="group-title">{group.institution}</h3>
						<ul class="rows" role="list">
							{#each group.accounts as account (account.id)}
								<li class="row">
									<div>
										<span class="name">{account.name}</span>
										<p class="muted small">
											{kindLabel(account.kind)} · {account.as_of ? `data from ${formatDay(account.as_of)}` : 'no data yet'}
										</p>
									</div>
									<span class="facts">
										{#if account.value_eur == null}
											<span class="tag danger">Missing</span>
										{:else if account.stale}
											<span class="tag danger">Stale</span>
										{/if}
										<strong class="number">{formatEur(account.value_eur)}</strong>
									</span>
								</li>
							{/each}
						</ul>
					{/each}
				</section>
			{/if}

			{#if overview && (overview.months.length || overview.categories.length)}
				<section class="panel block">
					<h2>Income and spending</h2>
					{#if overview.months.length}
						<ul class="rows" role="list">
							{#each [...overview.months].reverse().slice(0, 6) as m (m.month)}
								<li class="row">
									<div>
										<span class="name">{formatMonth(m.month)}</span>
										<p class="muted small">{m.statement_checked ? 'Statement checked' : 'Not checked'}</p>
									</div>
									<span class="facts number">
										<span>+{formatEur(m.income)}</span>
										<span>−{formatEur(m.spending)}</span>
										<strong>{formatEur(m.net, true)}</strong>
									</span>
								</li>
							{/each}
						</ul>
					{/if}
					{#if overview.categories.length}
						<h3 class="group-title">Top categories</h3>
						<div class="cat-list">
							{#each overview.categories.slice(0, 8) as c (c.category)}
								{const pct = $derived(maxCategory > 0 ? Math.max(2, ((toNumber(c.total) ?? 0) / maxCategory) * 100) : 0)}
								<div class="rule-row">
									<div class="row">
										<span class="small">{c.category}</span>
										<span class="facts number">{formatEur(c.monthly_avg)}/mo · <strong>{formatEur(c.total)}</strong></span>
									</div>
									<div class="track"><div class="fill warn-fill" style="width: {pct}%;"></div></div>
								</div>
							{/each}
						</div>
					{/if}
				</section>
			{/if}
		</div>
	{/if}
</div>

<style>
	.finance-page {
		display: grid;
		gap: 1.25rem;
	}
	.empty-state {
		display: grid;
		gap: 0.5rem;
	}
	.grid-top {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(22rem, 100%), 1fr));
		gap: 1rem;
		align-items: start;
	}
	.grid-two {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(22rem, 100%), 1fr));
		gap: 1rem;
		align-items: start;
	}
	.hero {
		display: grid;
		gap: 0.75rem;
	}
	.hero-head {
		display: flex;
		align-items: flex-start;
		justify-content: space-between;
		gap: 0.5rem;
	}
	.hero-value {
		font-size: clamp(1.75rem, 1.4rem + 1.2vw, 2.5rem);
		font-weight: 700;
		letter-spacing: -0.03em;
		line-height: 1.1;
	}
	.metrics {
		display: flex;
		flex-wrap: wrap;
		gap: 0.75rem 1.75rem;
	}
	.metrics > div {
		display: grid;
		gap: 0.1rem;
	}
	.metric-value {
		font-size: 1.125rem;
		font-weight: 600;
	}
	.stacked-bar {
		display: flex;
		gap: 2px;
		height: 0.875rem;
		border-radius: 0.375rem;
		overflow: hidden;
		background: var(--fill);
	}
	.bar-seg {
		min-width: 2px;
		height: 100%;
	}
	.legend-rows {
		display: grid;
		gap: 0.25rem;
	}
	.side-stack {
		display: grid;
		gap: 1rem;
	}
	.stat-tiles {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 1rem;
	}
	.tile {
		display: grid;
		gap: 0.125rem;
		text-decoration: none;
		color: inherit;
		transition: background-color var(--quick);
	}
	.tile:hover {
		background: var(--fill);
	}
	.tile-value {
		font-size: 1.375rem;
		font-weight: 650;
	}
	.warn {
		color: var(--warn);
		font-weight: 550;
	}
	.rule-row {
		display: grid;
		gap: 0.25rem;
	}
	.track {
		height: 0.4375rem;
		border-radius: 999px;
		background: var(--fill);
		overflow: hidden;
	}
	.fill {
		height: 100%;
		border-radius: 999px;
		background: var(--accent);
	}
	.warn-fill {
		background: var(--warn);
	}
	.group-title {
		margin-top: 0.5rem;
		font-size: 0.9375rem;
		color: var(--muted);
	}
	.cat-list {
		display: grid;
		gap: 0.5rem;
	}
	.options {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(13rem, 100%), 1fr));
		gap: 0.625rem;
	}
	.option {
		display: grid;
		gap: 0.25rem;
		align-content: start;
		padding: 0.75rem;
		border-radius: var(--radius-small);
		background: var(--fill);
	}
	.option.recommended {
		box-shadow: inset 0 0 0 1.5px var(--accent);
	}
</style>
