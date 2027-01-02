<script lang="ts">
	import { untrack } from 'svelte';
	import { clock, DAY_MINUTES, joined, minuteOf, without, type DayHours, type Part } from '#lib/hours.js';

	/** The exact times of one day, with the keyboard. Nothing is saved before **Save**. */
	let { day, label, disabled, save }: { day: DayHours; label: string; disabled: boolean; save: (day: DayHours) => void } = $props();
	const uid = $props.id();

	type Row = { part: Part; from: string; until: string };
	/** A time field has no 24:00, so the end of the day is 00:00 there. */
	const field = (minute: number) => clock(minute % DAY_MINUTES);
	const rowsOf = ({ work, free }: DayHours): Row[] =>
		[...work.map((range) => ({ part: 'work' as const, range })), ...free.map((range) => ({ part: 'free' as const, range }))]
			.sort((a, b) => a.range[0] - b.range[0])
			.map(({ part, range }) => ({ part, from: field(range[0]), until: field(range[1]) }));
	let rows = $state(untrack(() => rowsOf(day)));
	let changed = $state(false);
	let problem = $state('');
	let last = untrack(() => JSON.stringify(rows));
	// A stroke on the bar or an undo brings other times. A reload brings the same ones, and typed times stay then.
	$effect(() => {
		const next = rowsOf(day);
		const now = JSON.stringify(next);
		if (now === last) return;
		last = now;
		untrack(() => {
			rows = next;
			changed = false;
			problem = '';
		});
	});

	function add() {
		const last = rows.at(-1);
		const from = last ? Math.min(minuteOf(last.until) || DAY_MINUTES - 60, DAY_MINUTES - 60) : 9 * 60;
		rows.push({ part: 'free', from: clock(from), until: field(Math.min(from + 120, DAY_MINUTES)) });
		changed = true;
	}
	function submit(event: SubmitEvent) {
		event.preventDefault();
		const next: DayHours = { work: [], free: [] };
		for (const { part, from, until } of rows) {
			const [a, b] = [minuteOf(from), minuteOf(until) || DAY_MINUTES];
			if (a === null || b <= a) {
				problem = `${from || 'The start'} to ${until || 'the end'} is not a part of one day.`;
				return;
			}
			next[part].push([a, b]);
		}
		const work = joined(next.work);
		save({ work, free: without(joined(next.free), work) });
	}
</script>

<form aria-label="Times of {label}" onsubmit={submit} oninput={() => ((changed = true), (problem = ''))}>
	{#each rows as row, i (i)}
		<div class="row">
			<select class="input" aria-label="Kind" bind:value={row.part}><option value="work">Work</option><option value="free">Free</option></select>
			<label><span class="visually-hidden">From</span><input class="input" type="time" required step="300" bind:value={row.from} /></label>
			<span aria-hidden="true">–</span>
			<label><span class="visually-hidden">Until</span><input class="input" type="time" required step="300" aria-describedby={problem ? `${uid}-problem` : undefined} bind:value={row.until} /></label>
			<button type="button" class="button icon" aria-label="Remove {row.from} to {row.until}" onclick={() => (rows.splice(i, 1), (changed = true))}>
				<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg>
			</button>
		</div>
	{:else}
		<p class="muted small">Neither work nor free time.</p>
	{/each}
	<p id="{uid}-problem" class="problem small" role="alert">{problem}</p>
	<div class="ends">
		<button type="button" class="button quiet" onclick={add}>Add a time</button>
		{#if changed}<button class="button primary" {disabled}>Save</button>{/if}
	</div>
</form>

<style>
	form {
		display: grid;
		gap: 0.5rem;
	}
	.row {
		display: grid;
		grid-template-columns: 5.5rem minmax(0, 8rem) auto minmax(0, 8rem) auto;
		align-items: center;
		gap: 0.375rem;
	}
	.row .input {
		padding-inline: 0.5rem;
	}
	@media (width < 40rem) {
		/* A tap on the field opens the picker too, and the time needs the room. */
		input::-webkit-calendar-picker-indicator {
			display: none;
		}
	}
	.problem {
		color: var(--danger);
	}
	.problem:empty {
		display: none;
	}
	.ends {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		margin-left: -0.9375rem;
	}
</style>
