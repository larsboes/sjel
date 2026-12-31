<script lang="ts">
	import { formatDay, formatEur, formatPct } from '#lib/finance-format.js';
	import type { Rule, Rules, RuleState } from '#lib/server/finance/own-plan.js';

	let { report, holdingLink, mix, plan }: {
		report: Rules;
		holdingLink: (company: string) => string | null;
		/** Whether the page shows these parts, so that a link has a goal. */
		mix: boolean;
		plan: boolean;
	} = $props();

	const LABELS: Record<RuleState, string> = { reached: 'Needs a look', near: 'Soon', unknown: 'Cannot say', ok: 'Within' };
	const of = (state: RuleState) => report.rules.filter((r) => r.state === state);
	const look = $derived([...of('reached'), ...of('near')]);
	const unknown = $derived(of('unknown'));
	const within = $derived(of('ok'));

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
	/** A folded holding opens, so the link shows what it promises. */
	function unfold(href: string) {
		const goal = href.startsWith('#') && document.getElementById(href.slice(1));
		if (goal instanceof HTMLDetailsElement) goal.open = true;
	}
</script>

{#snippet rows(list: Rule[])}
	<ul class="rows" role="list">
		{#each list as r, i (i)}
			{const href = $derived(link(r))}
			{const facts = $derived([since(r), r.note].filter(Boolean).join(' · '))}
			<li class={['row', { opens: href }]}>
				<div>
					{#if href}
						<a class="name" {href} onclick={() => unfold(href)}>{wording(r)}</a>
					{:else}
						<span class="name">{wording(r)}</span>
					{/if}
					{#if facts}<p class="muted small">{facts}</p>{/if}
				</div>
				<span class="facts number">
					{#if r.value !== null}<span>{r.state === 'unknown' ? 'Last known' : 'Now'} {figure(r.value, r.unit)}</span>{/if}
					<span class={['tag', { danger: r.state === 'reached', strong: r.state === 'near' }]}>{LABELS[r.state]}</span>
				</span>
			</li>
		{/each}
	</ul>
{/snippet}

<section class="panel block" aria-labelledby="rules-title">
	<div class="row">
		<h2 id="rules-title">Your rules</h2>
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
	{#if unknown.length}
		<details open={!look.length}>
			<summary>Cannot say <span class="muted number">{unknown.length}</span></summary>
			{@render rows(unknown)}
		</details>
	{/if}
	{#if within.length}
		<details>
			<summary>Within your rules <span class="muted number">{within.length}</span></summary>
			{@render rows(within)}
		</details>
	{/if}
	{#if report.not_set.length}
		<details>
			<summary>Not set <span class="muted number">{report.not_set.length}</span></summary>
			<ul class="rows" role="list">
				{#each report.not_set as item (item.key)}
					<li class="row"><span>{item.text}</span><code class="muted">{item.where}</code></li>
				{/each}
			</ul>
		</details>
	{/if}
</section>

<style>
	summary {
		min-height: var(--target);
		align-content: center;
		cursor: pointer;
	}
</style>
