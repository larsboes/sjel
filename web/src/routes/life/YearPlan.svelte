<script lang="ts">
	import { untrack } from 'svelte';
	import { formatEur } from '#lib/finance-format.js';
	import Picture from '#lib/life/Picture.svelte';
	import type { Saved } from '#lib/life/saved.svelte.js';
	import type { Goal } from '#lib/server/life/views.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';

	let { goals, saved, onclose }: { goals: Goal[]; saved: Saved; onclose: () => void } = $props();
	// Keep the revision from when the sheet opened, including after a conflict.
	const rows = $state(untrack(() => goals.map(({ id, name, revision, picture, by, target, steps }) => ({
		id, name, revision, picture, by, target, next: steps.find((s) => !s.done)?.name,
		year: by?.toString() ?? '', euros: target?.toString() ?? ''
	}))));
	const edits = $derived(rows.flatMap(({ id, revision, by, target, year, euros }) => {
		const values: Record<string, string> = {};
		if (year.trim() !== (by?.toString() ?? '')) values.by = year.trim();
		if (euros.trim() !== (target?.toString() ?? '')) values.target_eur = euros.trim();
		return Object.keys(values).length ? [{ id, revision, values }] : [];
	}));
	const totals = $derived.by(() => {
		const sums = new Map<string, number>();
		for (const { year, euros } of rows) {
			const key = year.trim() || 'Someday';
			if (year && !/^(19|20|21)\d\d$/.test(year)) continue;
			if (/^\d{1,7}([.,]\d{1,2})?$/.test(euros) && Number(euros.replace(',', '.')) > 0) {
				sums.set(key, (sums.get(key) ?? 0) + Math.round(Number(euros.replace(',', '.')) * 100));
			}
		}
		return [...sums].sort(([a], [b]) => a.localeCompare(b));
	});
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!edits.length || await saved.change('goals', edits, 'Updated the year plan.')) onclose();
	}
</script>

<Sheet title="Plan by year" {onclose} wide>
	<form method="post" onsubmit={save}>
		<p class="small muted">Leave the year empty for Someday. Add a target only if the goal needs money.</p>
		{#each rows as row (row.id)}
			<fieldset>
				<legend>{row.name}</legend>
				<div class="entry">
					<div class="cover"><Picture id={row.picture} /></div>
					<div class="field">
						<label for="year-{row.id}">By year</label>
						<input class="input" id="year-{row.id}" name="year-{row.id}" inputmode="numeric" pattern="(19|20|21)[0-9][0-9]" maxlength="4" placeholder="Someday" bind:value={row.year} />
					</div>
					<div class="field">
						<label for="euros-{row.id}">Target (€)</label>
						<input class="input" id="euros-{row.id}" name="euros-{row.id}" inputmode="decimal" maxlength="10" autocomplete="off" bind:value={row.euros} />
					</div>
				</div>
				{#if row.next}<p class="small muted">Next · {row.next}</p>{/if}
			</fieldset>
		{/each}
		<footer>
			{#if totals.length}
				<ul role="list">
					{#each totals as [year, cents] (year)}<li>{year} · <b>{formatEur(cents / 100)}</b></li>{/each}
				</ul>
			{/if}
			{#if saved.message && !saved.batch}<p class="notice" role="alert">{saved.message}</p>{/if}
			{#if edits.length}
				<button class="button primary" disabled={saved.busy}>Save changes ({edits.length})</button>
			{:else if totals.length}
				<a class="button primary" href="/finance/investments#funding">Compare funding scenarios</a>
			{:else}
				<button class="button">Done</button>
			{/if}
		</footer>
	</form>
</Sheet>

<style>
	form { display: grid; gap: 1.25rem; grid-template-columns: minmax(0, 1fr); }
	fieldset { min-inline-size: 0; border: 0; padding: 0; margin: 0; }
	legend { font-weight: 600; padding: 0; overflow-wrap: anywhere; }
	.entry { display: grid; grid-template-columns: 17% 32% minmax(0, 1fr); align-items: end; gap: 0.75rem; margin-block: 0.5rem; }
	.cover { position: relative; block-size: 4.5rem; border-radius: 0.875rem; }
	.input { font-size: 1rem; min-block-size: 3rem; padding-inline: 0.5rem; }
	footer { position: sticky; inset-block-end: 0; padding-block: 0.75rem; background: var(--glass-strong); }
	ul { display: flex; gap: 1rem; overflow-x: auto; margin-block-end: 0.75rem; }
	li { flex: none; font-size: 0.875rem; font-variant-numeric: tabular-nums; }
</style>
