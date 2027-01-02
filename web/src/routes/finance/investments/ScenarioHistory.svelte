<script lang="ts">
	import { formatDay, formatEur, formatMonth } from '#lib/finance-format.js';
	import { differences, newest, overlap } from '#lib/life/comparison.js';
	import { ZONE } from '#lib/overview-time.js';
	import { monthName, type Choices } from '#lib/life/scenario.js';
	import { send } from '#lib/records/send.js';
	import type { Planning } from '#lib/server/finance/planning.js';
	import type { SavedScenario } from '#lib/server/finance/scenarios.js';

	import type { ValueDay } from '#lib/server/finance/history.js';
	import Observations from './Observations.svelte';
	import Plot, { type Scale } from './Plot.svelte';

	import type { BrokerReturns } from '#lib/server/overview/finance.js';
	let { plan, saved, choices, reuse, history, report }: {
		report: BrokerReturns | null;
		history: ValueDay[];
		plan: Planning;
		saved: SavedScenario[];
		choices: Choices | null;
		reuse: (scenario: SavedScenario) => string;
	} = $props();

	/** The answer to the last change. A page load that began before it can still bring the older list. */
	let answered = $state.raw<SavedScenario[]>([]);
	const items = $derived(newest(saved, answered));
	const active = $derived(items.filter((s) => !s.archived));
	const archived = $derived(items.filter((s) => s.archived));
	/** What the owner chose stays over a page load. An empty B means none. */
	let chosenA = $state('');
	let chosenB = $state<string>();
	const firstId = $derived(active.some((s) => s.id === chosenA) ? chosenA : (active[0]?.id ?? ''));
	const a = $derived(active.find((s) => s.id === firstId));
	const others = $derived(active.filter((s) => s.id !== firstId));
	const secondId = $derived(chosenB === '' || others.some((s) => s.id === chosenB) ? chosenB! : (others[0]?.id ?? ''));
	const b = $derived(others.find((s) => s.id === secondId));
	const chart = $derived(a ? overlap(a, b) : null);
	const changes = $derived(a && b ? differences(a, b) : []);
	let cursor = $derived(chart ? chart.end - chart.start : 0);
	const month = (m: number) => formatMonth(monthName(m));
	const date = new Intl.DateTimeFormat('en-GB', { timeZone: ZONE, dateStyle: 'medium', timeStyle: 'medium' });
	const label = (s: SavedScenario) => s.name + ' · ' + date.format(new Date(s.savedAt));
	const at = $derived(chart ? chart.first.map((_, i) => Date.parse(monthName(chart.start + i))) : []);
	/** `values` are cents. */
	const line = ({ x, y }: Scale, values: number[]) => values.map((value, i) => `${i ? 'L' : 'M'}${x(at[i]!).toFixed(1)},${y(value / 100).toFixed(1)}`).join('');
	let name = $state('');
	let note = $state('');
	let busy = $state(false);
	let message = $state('');
	let previous = '';
	let requestId = '';

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy || !choices || !name.trim()) return;
		const body = { name, note, choices, revision: plan.revision };
		const key = JSON.stringify(body);
		if (key !== previous) requestId = crypto.randomUUID();
		previous = key;
		busy = true;
		const answer = await send<{ scenarios: SavedScenario[]; id: string }>('POST', '/api/finance/scenarios', { ...body, id: requestId });
		busy = false;
		if ('problem' in answer) { message = answer.problem; return; }
		const before = firstId;
		answered = answer.done.scenarios;
		chosenA = answer.done.id;
		if (before && before !== chosenA) chosenB = before;
		message = 'Saved a dated copy. Earlier versions are unchanged.';
		previous = '';
	}
	async function toggle(s: SavedScenario) {
		if (busy) return;
		busy = true;
		const answer = await send<{ scenarios: SavedScenario[] }>('PATCH', '/api/finance/scenarios',
			{ id: s.id, revision: s.revision, archived: !s.archived });
		busy = false;
		if ('problem' in answer) { message = answer.problem; return; }
		answered = answer.done.scenarios;
		if (s.archived) chosenA = s.id;
		message = s.archived ? 'Restored.' : 'Archived. Restore it under Archived scenarios.';
	}
</script>

{#snippet summary(s: SavedScenario, key: string)}
	<div class="entry">
		<b>{key} · {s.name}</b>
		{#if s.note}<p>{s.note}</p>{/if}
		<p class="small">{formatEur(s.initial)} {s.broker ? (s.broker.tracked ? 'in Scalable securities and cash on ' : 'in securities on ') + formatDay(s.broker.day) : 'entered manually'} · {formatEur(s.monthly)}/month · {s.annual}% assumed</p>
		<p class="small">{formatEur(s.last)} left in {month(s.end)} · {formatEur(s.gap)} total shortfall</p>
		{#if s.firstGap !== null}<p class="small">First gap · {month(s.firstGap)}</p>{/if}
		{#key s.id}
			<Observations scenario={s} {history} {plan} {report} />
		{/key}
		<details>
			<summary>Goals and assumptions</summary>
			<p class="small">From {month(s.start)} · At 0% · {formatEur(s.flat.last)} left · {formatEur(s.flat.gap)} short</p>
			{#if s.stress}
				<p class="small">After a {s.stress.fall}% fall · {formatEur(s.stress.last)} left · {formatEur(s.stress.gap)} short</p>
			{/if}
			<ul role="list">
				{#each s.withdrawals as cost (cost.id)}
					<li class="small">{cost.name} · {formatEur(cost.amount)} in {month(cost.month)}{cost.delayed ? ' · delayed a year' : ''}</li>
				{:else}<li class="small">No goals included</li>{/each}
			</ul>
		</details>
		<div class="buttons">
			<button class="button quiet" type="button" disabled={busy} onclick={() => {
				message = reuse(s);
				name = s.name;
				note = s.note;
			}}>Use assumptions</button>
			<button class="button quiet" type="button" disabled={busy} onclick={() => toggle(s)}>Archive {key}</button>
		</div>
	</div>
{/snippet}

<section class="block history" aria-labelledby="history-heading">
	<h3 id="history-heading">Scenario history</h3>
	{#if choices}
		<form method="post" onsubmit={save}>
			<div class="field">
				<label for="scenario-name">Scenario name</label>
				<input class="input" id="scenario-name" name="name" autocomplete="off" required maxlength="80" bind:value={name} />
			</div>
			<div class="field">
				<label for="scenario-note">What changed? (optional)</label>
				<input class="input" id="scenario-note" name="note" autocomplete="off" maxlength="500" bind:value={note} />
			</div>
			<button class="button primary" disabled={busy}>Save a copy</button>
		</form>
	{:else if !items.length}
		<p class="small muted">Enter the assumptions above to save your first scenario.</p>
	{/if}
	{#if message}<p role="status">{message}</p>{/if}
	{#if a}
		<div class="pair">
			<div class="field">
				<label for="version-a">A · Saved scenario</label>
				<select class="input" id="version-a" bind:value={() => firstId, (id) => (chosenA = id)}>
					{#each active as s (s.id)}<option value={s.id}>{label(s)}</option>{/each}
				</select>
			</div>
			{#if others.length}
				<div class="field">
					<label for="version-b">B · Compare with</label>
					<select class="input" id="version-b" bind:value={() => secondId, (id) => (chosenB = id)}>
						<option value="">None</option>
						{#each others as s (s.id)}<option value={s.id}>{label(s)}</option>{/each}
					</select>
				</div>
			{/if}
		</div>
		{#if chart}
			{const now = $derived(month(chart.start + cursor))}
			{const left = $derived(chart.first[cursor]!)}
			{const right = $derived(chart.second[cursor])}
			<div class="block">
				<p class="number" role="status">
					<b>{now}</b> · A {formatEur(left / 100)}
					{#if right !== undefined} · B {formatEur(right / 100)} · A minus B <b>{formatEur((left - right) / 100, true)}</b>{/if}
				</p>
				{#if chart.end > chart.start}
					<Plot bind:index={cursor} {at} low={0} high={chart.peak / 100} value={left / 100} label="Comparison month" says={`${now} · ${formatEur(left / 100)}`}>
						{#snippet children(scale)}
							{#if b}<path class="second" d={line(scale, chart.second)} />{/if}
							<path d={line(scale, chart.first)} />
						{/snippet}
					</Plot>
					{#if b}<p class="muted small">A solid · B dashed</p>{/if}
				{/if}
			</div>
		{:else}
			<p>These periods do not overlap. Choose two scenarios that share a month.</p>
		{/if}
		{#if b && a.broker && b.broker && a.broker.scope !== b.broker.scope}
			<p>The starting portfolios cover different accounts.</p>
		{/if}
		{#if b}
			<div>
				<h4>What changed from B to A</h4>
				<ul class="rows small" role="list">
					{#each changes as change, i (i)}
						<li>{change}</li>
					{:else}
						<li>The time span, amounts, goal months and rates match.</li>
					{/each}
				</ul>
			</div>
		{/if}
		<div class="pair">
			{@render summary(a, 'A')}
			{#if b}{@render summary(b, 'B')}{/if}
		</div>
	{/if}
	{#if archived.length}
		<details>
			<summary>Archived scenarios ({archived.length})</summary>
			{#each archived as s (s.id)}
				<button type="button" class="button quiet" disabled={busy} onclick={() => toggle(s)}>Restore {label(s)}</button>
			{/each}
		</details>
	{/if}
	{#if items.length}<a href="/api/finance/scenarios" download>Export all versions as JSON</a>{/if}
</section>

<style>
	.history { border-block-start: 1px solid var(--line); padding-block-start: 1rem; overflow-wrap: anywhere; }
	form, .pair, .entry { display: grid; gap: 0.875rem; min-inline-size: 0; grid-template-columns: minmax(0, 1fr); align-content: start; }
	.field, .input { min-inline-size: 0; }
	.input { font-size: 1rem; min-block-size: 3rem; max-inline-size: 100%; }
	.entry { border-inline-start: 3px solid var(--accent); padding-inline-start: 0.875rem; }
	.entry + .entry { border-color: var(--muted); border-inline-start-style: dashed; }
	summary { cursor: pointer; line-height: 3rem; }
	path { fill: none; stroke: var(--accent); stroke-width: 2; stroke-linejoin: round; }
	path.second { stroke: var(--muted); stroke-dasharray: 6 4; }
	@media (width >= 65rem) {
		.pair { grid-template-columns: repeat(2, minmax(0, 1fr)); }
		form { grid-template-columns: minmax(0, 1fr) minmax(0, 1fr) auto; align-items: end; }
	}
</style>
