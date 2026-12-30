<script lang="ts">
	import { page } from '$app/state';
	import { browser } from '$app/env';
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { deadline, evaluate, monthIndex, monthName, wholeCents, type Choices } from '#lib/life/scenario.js';
	import Picture from '#lib/life/Picture.svelte';
	import { sameGoal } from '#lib/life/comparison.js';
	import type { Planning } from '#lib/server/finance/planning.js';
	import ScenarioChart from './ScenarioChart.svelte';
	import ScenarioHistory from './ScenarioHistory.svelte';
	import type { SavedScenario } from '#lib/server/finance/scenarios.js';

	import type { ValueDay } from '#lib/server/finance/history.js';
	import type { BrokerReturns } from '#lib/server/overview/finance.js';
	let { plan, saved, history, report }: { report: BrokerReturns | null; plan: Planning; saved: SavedScenario[]; history: ValueDay[] } = $props();
	const start = $derived(monthIndex(plan.today));
	const year = $derived(Math.floor(start / 12));
	const targets = $derived(plan.targets.map((t) => ({ ...t, month: deadline(t, plan.today) })));
	const eligible = $derived(targets.filter((t) => t.month !== null));
	let selected = $derived(eligible.filter((t) => t.source === 'life').map((t) => t.id));
	let later = $state<string[]>([]);
	const lastYear = $derived(Math.max(year + 1, ...eligible.filter((t) => selected.includes(t.id))
		.map((t) => Math.floor(deadline(t, plan.today, later.includes(t.id))! / 12))));
	let horizon = $state<number | undefined>(undefined);
	const until = $derived(horizon ?? Math.max(year + 5, lastYear));
	let custom = $derived(!!plan.problem);
	let cash = $state<number | undefined>(undefined);
	let monthly = $state<number | undefined>(undefined);
	let annual = $state<number | undefined>(0);
	let shock = $state('');
	let tracked = $state(false);
	const initial = $derived(tracked ? plan.tracked?.value : custom ? cash : plan.value);
	const fall = $derived(custom || tracked ? undefined : plan.crashes.find((c) => c.fall === shock));
	const choices: Choices | null = $derived(initial == null || monthly == null || annual == null ? null : {
		tracked, cash: custom && !tracked ? initial : null, monthly, annual, until, shock: fall?.fall ?? '',
		selected, later: later.filter((id) => selected.includes(id))
	});
	const result = $derived(choices && evaluate(plan, choices));
	const withdrawals = $derived(result?.assumptions.withdrawals ?? []);
	const dates = $derived(Map.groupBy(withdrawals, (w) => w.month));
	const title = $derived(eligible.length ? 'Plan for your goals' : 'Plan ahead');
	let expanded = $derived(saved.length > 0 || eligible.length > 0 || (browser && page.url.hash === '#funding'));

	function reuse(s: SavedScenario): string {
		tracked = !!s.broker?.tracked && s.broker.scope === plan.tracked?.scope;
		custom = !!plan.problem || !s.broker || (!!s.broker.tracked && !tracked);
		cash = custom ? s.initial : undefined;
		monthly = s.monthly;
		annual = s.annual;
		horizon = Math.max(year + 1, Math.floor(s.end / 12));
		shock = !custom && plan.crashes.some((c) => c.fall === s.stress?.fall) ? s.stress?.fall ?? '' : '';
		const same = s.withdrawals.filter((cost) => eligible.some((t) => sameGoal(cost, t)));
		selected = same.map((w) => w.id);
		later = same.filter((w) => w.delayed).map((w) => w.id);
		const skipped = s.withdrawals.length - same.length;
		return [
			'Review current goal amounts and dates above.',
			tracked ? 'Using the current Scalable balance.' : custom ? 'Using the saved amount as a manual starting value.' : 'Using the current portfolio.',
			!tracked && !custom && s.broker && s.broker.scope !== plan.scope ? 'The current portfolio covers different accounts.' : '',
			skipped ? skipped + ' goals could not be matched.' : '',
			s.stress && !shock ? 'The saved stress test is unavailable.' : '',
			horizon * 12 + 11 !== s.end ? 'The end year moved to next year.' : ''
		].filter(Boolean).join(' ');
	}
</script>

<details id="funding" class="panel" bind:open={expanded}>
	<summary><strong>{title}</strong> <span class="muted small">Compare scenarios</span></summary>
	<div class="block">
		<p class="small muted">Only saved scenarios persist. Comparing them changes no orders or policies.</p>
		{#if targets.length}
			<fieldset>
				<legend>Which goals draw from this money?</legend>
				{#each targets as target (target.id)}
					<div class="target">
						<label class="choice">
							<input type="checkbox" name="goals" disabled={target.month === null} value={target.id} bind:group={selected} />
							{#if target.picture}<span class="picture"><Picture id={target.picture} /></span>{/if}
							<span>
								<b>{target.name}</b>
								<span class="small muted">{target.href ? 'Life' : 'Policy'} · {target.due ? formatDay(target.due) : 'Set a year'} · {target.amount ? formatEur(target.amount) : 'Missing amount'}</span>
								{#if target.due && target.due < plan.today}<span class="small">Past deadline · review first</span>{/if}
							</span>
						</label>
						{#if target.href}<a href={target.href}>Open goal</a>{/if}
						{#if selected.includes(target.id)}
							<label class="choice small"><input type="checkbox" name="delay" value={target.id} bind:group={later} />Try a year later</label>
						{/if}
					</div>
				{/each}
				{#if targets.some((t) => !t.href)}
					<p class="small muted">Policy goals start unchecked. Select each expense once, even if it also appears in Life.</p>
				{/if}
			</fieldset>
		{:else}
			<p><a href="/life">Open Life</a> to give a goal a year and funding target.</p>
		{/if}
		<div class="layout">
			<div class="inputs">
				{#if plan.tracked || tracked}
					<label class="choice"><input type="checkbox" bind:checked={tracked} />Use Scalable securities and broker cash</label>
				{/if}
				{#if tracked}
					{#if plan.tracked}
						<p><b>{formatEur(plan.tracked.value)}</b> · {formatDay(plan.tracked.day)}</p>
						<p class="small muted">Excludes overnight savings. The assumed return applies to the combined balance.</p>
					{:else}
						<p>Refresh Finance or uncheck Scalable to change the starting amount.</p>
					{/if}
				{:else if plan.problem}
					<p class="small">{plan.problem} Enter your own starting amount or refresh Finance on the Mac.</p>
				{:else}
					<label class="choice"><input type="checkbox" name="custom" bind:checked={custom} />Use my own starting amount</label>
				{/if}
				{#if !tracked && custom}
					<div class="field">
						<label for="starting">Starting amount (€)</label>
						<input class="input" id="starting" name="starting" type="number" inputmode="decimal" min="0" step="0.01" bind:value={cash} />
					</div>
				{:else if !tracked}
					<p>All securities · <b>{formatEur(plan.value)}</b><br/><span class="small muted">As of {formatDay(plan.day)} · excludes cash</span></p>
					{#if plan.crashes.length}
						<div class="field">
							<label for="shock">Compare an immediate market fall</label>
							<select id="shock" class="input" name="shock" bind:value={shock}>
								<option value="">No stress test</option>
								{#each plan.crashes as crash (crash.fall)}
									<option value={crash.fall}>−{crash.fall}% · {formatEur(crash.after)} left</option>
								{/each}
							</select>
							{#if fall}<p class="small muted">Mac risk model · {formatDay(plan.riskDay)}</p>{/if}
						</div>
					{:else}
						<p class="small muted">No matching complete risk report for a stress test.</p>
					{/if}
				{/if}
				<div class="field">
					<label for="contribution">Monthly contribution (€)</label>
					<input class="input" id="contribution" name="monthly" type="number" inputmode="decimal" min="0" step="0.01" bind:value={monthly} />
					{#if plan.monthly !== null}
						<button class="button quiet" type="button" onclick={() => (monthly = plan.monthly ?? undefined)}>Use policy · {formatEur(plan.monthly)}</button>
					{/if}
				</div>
				<div class="pair">
					<div class="field">
						<label for="assume">Assumed annual return (%)</label>
						<input class="input" id="assume" name="annual" type="number" min="-99.99" step="0.01" bind:value={annual} />
					</div>
					<div class="field">
						<label for="through">Through December</label>
						<input class="input" id="through" name="through" type="number" inputmode="numeric" min={lastYear} max={year + 99} placeholder={String(until)} bind:value={horizon} />
					</div>
				</div>
			</div>
			<div class="output">
				{#if result}
					{const main = $derived(result.scenario)}
					<div role="status">
						{#if main.firstGap}
							<h3>First gap · {formatMonth(monthName(main.firstGap.month))}</h3>
							<p>Short by {formatEur(main.firstGap.gap)} then. Total gaps · {formatEur(main.gap)}</p>
						{:else}
							<h3>{formatEur(main.last)} left in December {until}</h3>
							{#if withdrawals.length}<p>All selected costs fit under these assumptions.</p>{/if}
						{/if}
						{#if result.annual !== 0}<p class="small">At 0% · {formatEur(result.flat.last)} left · {formatEur(result.flat.gap)} short</p>{/if}
						{#if result.stress}<p class="small">After the fall · {formatEur(result.stress.last)} left · {formatEur(result.stress.gap)} short</p>{/if}
					</div>
					<ScenarioChart {...result} {shock} />
					{#if withdrawals.length}
						<ul class="rows" role="list">
							{#each main.points.filter((p) => p.needed) as p (p.month)}
								<li>
									<b>{formatMonth(monthName(p.month))} · {dates.get(p.month)?.map((w) => w.name).join(' + ')}</b>
									<p>{formatEur(p.needed)} due · {p.gap ? formatEur(p.gap) + ' short' : formatEur(p.balance) + ' left'}</p>
								</li>
							{/each}
						</ul>
					{/if}
				{:else}
					<p role="status">
						{#if initial == null || initial < 0}Enter a starting amount of zero or more.
						{:else if monthly == null || monthly < 0}Enter a monthly contribution. Use zero for a one-off investment.
						{:else if (custom && !wholeCents(initial)) || !wholeCents(monthly)}Use at most two decimal places for euro amounts.
						{:else if annual == null || annual <= -100}Enter an assumed return above −100%.
						{:else if lastYear > year + 99}Deselect deadlines after {year + 99} to compare the others.
						{:else if !Number.isInteger(until) || until < lastYear || until > year + 99}Choose a year from {lastYear} to {year + 99}. Include all selected deadlines.
						{:else}These values exceed the calculation range. Shorten the period or reduce the amounts.{/if}
					</p>
				{/if}
			</div>
		</div>
		<ScenarioHistory {report} {plan} {saved} {reuse} {history} choices={result ? choices : null} />
		<details>
			<summary>How the comparison works</summary>
			<p class="small muted">The return is an assumption. Each month uses the same growth factor. Contributions arrive at month-end, starting next month. Life costs come out at year-end. Policy costs come out before their month starts, or now if due this month. A missed cost stays short. Later savings remain available for later goals. The model omits taxes, fees and inflation.</p>
		</details>
	</div>
</details>

<style>
	#funding { min-inline-size: 0; scroll-margin-block-start: 5rem; }
	summary { cursor: pointer; line-height: 1.5; padding-block: 0.5rem; }
	summary strong { margin-inline-end: 0.75rem; font-size: 1.125rem; }
	fieldset { border: 0; padding: 0; margin: 0; min-inline-size: 0; }
	legend { font-weight: 600; padding: 0; }
	.target, .choice { display: flex; align-items: center; gap: 0.75rem; }
	.target { flex-wrap: wrap; column-gap: 1.25rem; row-gap: 0; border-block-end: 1px solid var(--line); padding-block: 0.375rem; }
	.target > .choice:first-child { flex: 1 1 16rem; }
	.choice { min-block-size: 3rem; cursor: pointer; }
	.choice span { display: block; overflow-wrap: anywhere; }
	input[type='checkbox'] { flex: none; inline-size: 1.25rem; block-size: 1.25rem; accent-color: var(--accent); }
	.picture { flex: none; position: relative; inline-size: 3rem; block-size: 3.5rem; border-radius: 0.75rem; }
	.layout, .inputs, .pair, .output { display: grid; align-content: start; gap: 1rem; min-inline-size: 0; grid-template-columns: minmax(0, 1fr); }
	.pair { grid-template-columns: repeat(2, minmax(0, 1fr)); align-items: end; }
	.output { border-block-start: 1px solid var(--line); padding-block-start: 1rem; overflow-wrap: anywhere; }
	.input { font-size: 1rem; min-block-size: 3rem; min-inline-size: 0; }
	@media (width >= 65rem) {
		.layout { grid-template-columns: minmax(15rem, 1fr) minmax(0, 1.8fr); gap: 2rem; }
		.output { border: 0; padding: 0; }
	}
</style>
