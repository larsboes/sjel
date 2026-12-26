<script lang="ts">
	import { goto } from '$app/navigation';
	import { formatMoney } from '#lib/trips/money.js';
	import { lengthText, windowText } from '#lib/trips/possible.js';
	import { formatDuration, formatRange } from '#lib/trips/time.js';
	import CompareTable, { UNKNOWN } from '#lib/trips/ui/CompareTable.svelte';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import { counted } from '#lib/ui/text.js';

	let { data } = $props();
	type Trip = (typeof data.chosen)[number];
	const picked = $derived(data.chosen.map((t) => t.id));

	const ROWS: [string, (t: Trip) => string | string[]][] = [
		['When', (t) => (t.start ? formatRange(t.start, t.end) : t.windows.length ? t.windows.map(windowText) : UNKNOWN)],
		['Length', (t) => (t.start ? counted(t.days, 'day') : lengthText(t.length) || UNKNOWN)],
		['Route', (t) => t.route],
		['Cost in the plan', (t) => [...t.costs.map((c) => formatMoney(c.minor, c.currency)), t.unpriced ? `${t.unpriced} without a price` : ''].filter(Boolean)],
		['Travel time in the plan', (t) => [t.travel.ms ? formatDuration(t.travel.ms) : '', t.travel.missing ? `${counted(t.travel.missing, 'leg')} without a time` : ''].filter(Boolean)],
		['Shortlist', (t) => t.shortlist],
		['Open questions', (t) => t.open]
	];
	/** Two trips have the same own field when its name is the same. */
	const own = $derived([...new Set(data.chosen.flatMap((t) => t.own.map((f) => f.name)))].map((label) => ({ label, values: data.chosen.map((t) => t.own.find((f) => f.name === label)?.value ?? '') })));
	const rows = $derived([...ROWS.map(([label, read]) => ({ label, values: data.chosen.map(read) })), ...own]);
	function choose(form: HTMLFormElement) {
		const query = new URLSearchParams(new FormData(form).getAll('trip').map((id) => ['trip', String(id)]));
		void goto(`?${query}`, { reset: false, replaceState: true });
	}
</script>

<svelte:head><title>Compare trips · Sjel</title></svelte:head>

<div class="page" data-wide>
	<div class="top"><a class="button icon" href="/trips" aria-label="Back to the trips"><Icon name="left" /></a><h1>Compare trips</h1></div>
	<form method="get" onchange={(e) => choose(e.currentTarget)}>
		<fieldset>
			<legend class="muted small">Two to four trips</legend>
			{#each data.trips as trip (trip.id)}
				{const on = $derived(picked.includes(trip.id))}
				<label><input type="checkbox" name="trip" value={trip.id} checked={on} disabled={!on && picked.length >= data.most} />{trip.title}</label>
			{/each}
		</fieldset>
		<noscript><button class="button">Compare</button></noscript>
	</form>
	{#if data.chosen.length > 1}
		<CompareTable columns={data.chosen.map((t) => ({ id: t.id, title: t.title, href: `/trips/${encodeURIComponent(t.id)}` }))} {rows} />
		<p class="muted small">Costs and travel times are sums of what each plan holds. Alternatives and the shortlist are not in them.</p>
	{:else}<p class="empty">Choose at least two trips.</p>{/if}
</div>

<style>
	.page {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.5rem;
	}
	.top {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		margin-left: -0.75rem;
	}
	fieldset {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1.5rem;
		margin: 0;
		padding: 0;
		border: 0;
	}
	legend {
		padding: 0;
	}
	label {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: var(--target);
	}
	label:has(:disabled) {
		color: var(--muted);
	}
	input {
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
</style>
