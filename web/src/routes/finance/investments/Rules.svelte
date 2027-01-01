<script lang="ts">
	import { formatDay, formatEur, formatPct } from '#lib/finance-format.js';
	import type { Rule, Rules, RuleState } from '#lib/server/finance/own-plan.js';

	let { report, holdingLink, open, mix, plan }: {
		report: Rules;
		holdingLink: (company: string) => string | null;
		/** Unfolds what a link on this page names. */
		open: (href: string) => void;
		/** Whether the page shows these parts, so that a link has a goal. */
		mix: boolean;
		plan: boolean;
	} = $props();

	/** The other two states are the heading above their rules. */
	const LABELS: Partial<Record<RuleState, string>> = { reached: 'Needs a look', near: 'Soon' };
	const of = (state: RuleState) => report.rules.filter((r) => r.state === state);
	const look = $derived([...of('reached'), ...of('near')]);
	const unknown = $derived(of('unknown'));
	const within = $derived(of('ok'));
	/** In an old copy every rule has the same reason, so the card says it once. */
	const reason = $derived(unknown.length > 1 && unknown.length === report.rules.length && unknown.every((r) => r.note && r.note === unknown[0]!.note) ? unknown[0]!.note : null);
	const rest = $derived([
		...(unknown.length && look.length ? [`${unknown.length} cannot say`] : []),
		...(within.length ? [`${within.length} within`] : []),
		...(report.not_set.length ? [`${report.not_set.length} not set`] : [])
	]);

	function figure(value: string, unit: string, points = 'pp'): string {
		if (unit === 'eur') return formatEur(value);
		if (unit === 'pct') return formatPct(value);
		if (unit === 'date') return formatDay(value);
		return `${value.replace(/\.0$/, '').replace('-', '−')} ${points}`;
	}
	const wording = (r: Rule) => r.rule.replace('{limit}', () => (r.limit === null ? 'the limit' : figure(r.limit, r.unit, 'percentage points')));
	const since = (r: Rule) =>
		r.since && `Since ${r.kind === 'step' ? 'the week of ' : ''}${formatDay(r.since)}${r.since_or_earlier ? ' or earlier' : ''}`;

	/** The part that explains a rule. */
	function link(r: Rule): string | null {
		if (r.kind === 'band') return mix ? '#allocation-title' : null;
		if (r.kind === 'review') return plan ? '#plan-title' : null;
		if (r.kind === 'order' || r.kind === 'allowance') return '/finance/taxes#allowance';
		if (r.kind === 'reserve') return '/finance#accounts';
		return r.company && holdingLink(r.company);
	}
</script>

{#snippet rows(list: Rule[])}
	<ul class="rows" role="list">
		{#each list as r, i (i)}
			{const href = $derived(link(r))}
			{const facts = $derived([since(r), r.note === reason ? null : r.note].filter(Boolean).join(' · '))}
			<li class={['row', { opens: href }]}>
				<div>
					{#if href}
						<a class="name" {href} onclick={() => open(href)}>{wording(r)}</a>
					{:else}
						<span class="name">{wording(r)}</span>
					{/if}
					{#if facts}<p class="muted small">{facts}</p>{/if}
				</div>
				<span class="facts number">
					{#if r.value !== null}<span>{r.state === 'unknown' ? 'Last known' : 'Now'} {figure(r.value, r.unit)}</span>{/if}
					{#if LABELS[r.state]}<span class={['tag', { danger: r.state === 'reached', strong: r.state === 'near' }]}>{LABELS[r.state]}</span>{/if}
				</span>
			</li>
		{/each}
	</ul>
{/snippet}

<section class="panel block" aria-labelledby="rules-title">
	<div class="row tight">
		<h2 id="rules-title">Your rules{#if look.length}{' '}<span class="count">{look.length} of {report.rules.length}</span>{/if}</h2>
		<span class="muted small">Checked {formatDay(report.as_of)}</span>
	</div>
	{#if look.length}
		{@render rows(look)}
	{:else if within.length && !unknown.length}
		<p>Everything is within your rules.</p>
	{:else if within.length}
		<p>Nothing else needs a look.</p>
	{:else if !unknown.length}
		<p class="muted">You have not written a rule yet.</p>
	{/if}
	{#if reason}
		<p>Cannot say. {reason}</p>
		<details>
			<summary>Last known{' '}<span class="muted number">{unknown.length}</span></summary>
			{@render rows(unknown)}
		</details>
	{:else if unknown.length && !look.length}
		<h3>Cannot say</h3>
		{@render rows(unknown)}
	{/if}
	{#if rest.length}
		<details>
			<summary>{rest.join(' · ')}</summary>
			<div class="block">
				{#if unknown.length && look.length}
					<h3>Cannot say</h3>
					{@render rows(unknown)}
				{/if}
				{#if within.length}
					<h3>Within your rules</h3>
					{@render rows(within)}
				{/if}
				{#if report.not_set.length}
					<h3>Not set</h3>
					<ul class="rows" role="list">
						{#each report.not_set as item (item.key)}
							<li class="row"><span>{item.text}</span><code class="muted">{item.where}</code></li>
						{/each}
					</ul>
				{/if}
			</div>
		</details>
	{/if}
</section>

<style>
	h3 {
		margin-top: 0.5rem;
	}
	summary {
		min-height: var(--target);
		align-content: center;
		cursor: pointer;
	}
</style>
