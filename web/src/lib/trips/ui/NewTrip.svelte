<script lang="ts">
	import { goto } from '$app/navigation';
	import type { Operation } from '../model.js';
	import { send } from './planner.svelte.js';

	const uid = $props.id();
	let start = $state('');
	let dated = $state(false);
	const year = new Date().getFullYear();
	const SEASONS = { '': 'Any time', spring: 'Spring', summer: 'Summer', autumn: 'Autumn', winter: 'Winter' };
	const MONTHS: Record<string, [string, string, number]> = { spring: ['03', '05', 0], summer: ['06', '08', 0], autumn: ['09', '11', 0], winter: ['12', '02', 1] };
	let error = $state('');
	let busy = $state(false);

	async function create(event: SubmitEvent) {
		event.preventDefault();
		const data = new FormData(event.currentTarget as HTMLFormElement);
		const value = (name: string) => String(data.get(name)).trim();
		busy = true;
		error = '';
		try {
			const [min, max] = [Number(data.get('min')), Number(data.get('max'))];
			const length = min || max ? { min: min || max, max: max || min } : null;
			const rough = dated ? '' : value('year');
			const season = MONTHS[value('season')];
			const range = season ? { from: `${rough}-${season[0]}`, to: `${Number(rough) + season[2]}-${season[1]}` } : { from: rough, to: rough };
			const operations: Operation[] = [
				...(rough ? [{ type: 'add_window' as const, window: { id: crypto.randomUUID(), ...range, note: '' } }] : []),
				...(!dated && length ? [{ type: 'update_trip' as const, changes: { length } }] : []),
				...(!dated && length ? Array.from({ length: length.min }, () => ({ type: 'add_day' as const, day: { id: crypto.randomUUID(), title: '' } })) : [])
			];
			const { id } = await send<{ id: string }>('/api/trips', {
				title: value('title'),
				start: dated ? value('start') || null : null,
				end: dated ? value('end') || null : null,
				timezone: 'Europe/Berlin',
				currency: 'EUR',
				operations
			});
			await goto(`/trips/${encodeURIComponent(id)}`);
		} catch (problem) {
			error = (problem as Error).message;
		} finally {
			busy = false;
		}
	}
</script>

<form onsubmit={create}>
	<div class="field"><label for="{uid}-title">Name</label><input id="{uid}-title" name="title" class="input" required maxlength="200" autocomplete="off" placeholder="Where to?" /></div>
	{#if dated}
		<div class="two">
			<div class="field"><label for="{uid}-start">First day</label><input id="{uid}-start" name="start" class="input" type="date" required bind:value={start} /></div>
			<div class="field"><label for="{uid}-end">Last day</label><input id="{uid}-end" name="end" class="input" type="date" required min={start || undefined} /></div>
		</div>
	{:else}
		<div class="two">
			<div class="field"><label for="{uid}-season">Time of the year</label><select id="{uid}-season" name="season" class="input">{#each Object.entries(SEASONS) as [value, label] (value)}<option {value}>{label}</option>{/each}</select></div>
			<div class="field"><label for="{uid}-year">Year</label><select id="{uid}-year" name="year" class="input" value={String(year + 1)}>{#each [0, 1, 2, 3] as more (more)}<option value={String(year + more)}>{year + more}</option>{/each}</select></div>
		</div>
		<div class="two">
			<div class="field"><label for="{uid}-min">At least, days</label><input id="{uid}-min" name="min" class="input" type="number" inputmode="numeric" min="1" max="99" placeholder="Open" /></div>
			<div class="field"><label for="{uid}-max">At most, days</label><input id="{uid}-max" name="max" class="input" type="number" inputmode="numeric" min="1" max="99" placeholder="Open" /></div>
		</div>
	{/if}
	<label class="check"><input type="checkbox" bind:checked={dated} />I know the dates</label>
	{#if error}<p class="problem" role="alert">{error}</p>{/if}
	<button class="button primary" disabled={busy}>Create the trip</button>
</form>

<style>
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	.two {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.75rem;
	}
	.check {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
	}
	.check input {
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.problem {
		color: var(--danger);
	}
</style>
