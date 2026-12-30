<script lang="ts">
	import { goto } from '$app/navigation';
	import { send } from '#lib/records/send.js';
	import type { Pin, Years } from '#lib/server/life/views.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import AreaField from './AreaField.svelte';
	import Picture from './Picture.svelte';
	import When from './When.svelte';

	/** A goal needs only a name. `pins` are what it grew from. */
	let { pins = [], areas, years, onclose }: { pins?: Pin[]; areas: string[]; years: Years; onclose: () => void } = $props();
	let name = $state('');
	let area = $derived(pins.find((pin) => pin.area)?.area ?? '');
	let by = $state<number | null>(null);
	let target = $state('');
	let why = $derived(pins.length === 1 ? pins[0]!.why : '');
	let problem = $state('');
	let busy = $state(false);
	// A second try after a lost answer sends the same ID, so it cannot make the goal twice.
	const id = crypto.randomUUID();

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy) return;
		busy = true;
		const answer = await send('POST', '/api/records/goals', { id, name, values: { area, why, by: by === null ? '' : String(by), target_eur: target, pins: pins.map((pin) => pin.id) } });
		if ('problem' in answer) {
			busy = false;
			problem = answer.problem;
			return;
		}
		await goto(`/life/goals/${id}`);
		onclose();
	}
</script>

<Sheet title="New goal" {onclose}>
	<form onsubmit={save}>
		{#if pins.some((pin) => pin.picture)}
			<div class="strip" aria-hidden="true">{#each pins.filter((pin) => pin.picture) as pin (pin.id)}<span><Picture id={pin.picture} /></span>{/each}</div>
		{/if}
		<div class="field">
			<label for="goal-name">What do you want?</label>
			<!-- svelte-ignore a11y_autofocus (the owner asked for this form, and it needs only this field) -->
			<input id="goal-name" class="input" maxlength="200" autocomplete="off" required autofocus bind:value={name} />
		</div>
		<AreaField bind:value={area} {areas} />
		<div class="field"><span class="label">When</span><When {by} {years} onchange={(year) => (by = year)} /></div>
		<div class="field">
			<label for="goal-target">Funding target in euros (optional)</label>
			<input id="goal-target" class="input" name="target_eur" inputmode="decimal" autocomplete="off" maxlength="10" bind:value={target} />
		</div>
		<div class="field">
			<label for="goal-why">Why, in one line</label>
			<textarea id="goal-why" class="input" rows="2" bind:value={why}></textarea>
		</div>
		{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
		<button class="button primary" disabled={busy}>Save goal</button>
	</form>
</Sheet>

<style>
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	.strip {
		display: flex;
		gap: 0.5rem;
		overflow-x: auto;
	}
	.strip span {
		position: relative;
		flex: none;
		width: 5rem;
		height: 6rem;
		border-radius: 1rem;
	}
</style>
