<script lang="ts">
	import { untrack } from 'svelte';
	import { page } from '$app/state';
	import { clock, DAY_MINUTES, hoursOn, minutesOf, USUAL, valuesOf, WEEKDAYS, without, type DayHours, type Part, type Range } from '#lib/hours.js';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import { addDays, formatDuration, formatRange, isDate, longDay, weekday } from '#lib/trips/time.js';
	import CalendarHead from '../CalendarHead.svelte';
	import { Agenda } from '../agenda.svelte.js';
	import { minutes } from '../week.js';
	import DayBar from './DayBar.svelte';
	import DayTimes from './DayTimes.svelte';

	let { data } = $props();
	const saved = new Saved();
	const NAMES = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
	const mondayOf = (date: string) => addDays(date, -((new Date(date).getUTCDay() + 6) % 7));

	/** The Monday of a real week, or null for the usual one. */
	const monday = $derived.by(() => {
		// The date field of the head sends a day beside the week of the page.
		const asked = page.url.searchParams.get('date') ?? page.url.searchParams.get('week');
		return isDate(asked) ? mondayOf(asked) : null;
	});
	const thisWeek = $derived(mondayOf(data.today));
	const nextWeek = $derived(addDays(thisWeek, 7));

	type Day = { key: string; name: string; short: string; number: string; hours: DayHours; revision: string | null; own: boolean; past: boolean };
	const days = $derived(
		WEEKDAYS.map((key, i): Day => {
			if (!monday) {
				const record = data.hours.find((h) => h.weekday === key);
				const { work, free } = record ?? USUAL;
				return { key, name: NAMES[i]!, short: NAMES[i]!.slice(0, 3), number: '', hours: { work, free: without(free, work) }, revision: record?.revision ?? null, own: false, past: false };
			}
			const date = addDays(monday, i);
			const record = data.hours.find((h) => h.date === date);
			return { key: date, name: longDay(date), short: weekday(date), number: String(Number(date.slice(8))), hours: hoursOn(data.hours, date), revision: record?.revision ?? null, own: !!record, past: date < data.today };
		})
	);
	const first = $derived(Math.min(6, ...days.flatMap(({ hours }) => [...hours.work, ...hours.free].map(([from]) => Math.floor(from / 60)))));
	const total = (part: Part) => formatDuration(days.reduce((sum, { hours }) => sum + minutesOf(hours[part]), 0) * 60_000);

	let brush = $state<Part | 'clear'>('work');
	let opened = $state('');

	const agenda = new Agenda();
	$effect(() => {
		const start = monday;
		if (start) return untrack(() => agenda.watch(start, 7));
	});
	function eventsOn(date: string): Range[] {
		const day = monday && !agenda.busy ? agenda.schedule?.days.find((d) => d.date === date) : undefined;
		return day ? agenda.events(day).filter((e) => !e.allDay).map((e): Range => [minutes(e.from, date), minutes(e.until, date)]).filter(([a, b]) => b > a) : [];
	}

	const edit = (day: Day, hours: DayHours | null) => ({ ...(monday ? { date: day.key } : { weekday: day.key }), revision: day.revision, parts: hours && valuesOf(hours) });
	const change = (day: Day, hours: DayHours) => saved.hours([edit(day, hours)], `${day.name}: ${said(hours)}`);
	const copy = (from: Day, to: Day[], word: string) => saved.hours(to.filter((d) => d !== from).map((d) => edit(d, from.hours)), `${from.name} copied to ${word}.`);

	const times = (ranges: Range[]) => ranges.map(([from, until]) => `${clock(from)} – ${clock(until)}`).join(', ');
	function said({ work, free }: DayHours): string {
		const parts = [work.length && `Work ${times(work)}`, free.length && `Free ${times(free)}`].filter(Boolean);
		return parts.join(' · ') || 'No work and no free time';
	}
	const LATE = [...Array(3).keys()].map((i) => i * 6 + 6).concat(24);
</script>

<svelte:head><title>Hours · Sjel</title></svelte:head>

<CalendarHead
	view="hours"
	date={monday}
	selected={monday ?? data.today}
	range={monday ? formatRange(monday, addDays(monday, 6)) : 'Usual week'}
	step="week"
	action="/calendar/hours"
	keep={['week', monday ?? thisWeek]}
	moves={[`/calendar/hours?week=${addDays(monday ?? thisWeek, -7)}`, `/calendar/hours?week=${thisWeek}`, `/calendar/hours?week=${addDays(monday ?? thisWeek, 7)}`]}
>
	<nav class="segments" aria-label="Week" data-sveltekit-reset="false">
		<a aria-current={!monday ? 'page' : undefined} href="/calendar/hours">Usual week</a>
		<a aria-current={monday === thisWeek ? 'page' : undefined} href="/calendar/hours?week={thisWeek}">This week</a>
		<a aria-current={monday === nextWeek ? 'page' : undefined} href="/calendar/hours?week={nextWeek}">Next week</a>
	</nav>
</CalendarHead>

<section class="panel" aria-label={monday ? 'This week' : 'Usual week'}>
	<div class="head">
		<fieldset class="segments">
			<legend class="visually-hidden">What a stroke on a day does</legend>
			<label><input type="radio" name="brush" value="work" bind:group={brush} /><i class="work"></i>Work</label>
			<label><input type="radio" name="brush" value="free" bind:group={brush} /><i class="free"></i>Free</label>
			<label><input type="radio" name="brush" value="clear" bind:group={brush} />Clear</label>
		</fieldset>
		<p class="muted small number">{total('work')} work · {total('free')} free</p>
	</div>
	<div class="scale number" aria-hidden="true">
		<svg>
			{#each LATE.filter((hour) => hour >= first) as hour (hour)}<text x={`${((hour - first) / (24 - first)) * 100}%`} y="0.875rem" text-anchor={hour === first ? 'start' : hour === 24 ? 'end' : 'middle'}>{hour}</text>{/each}
		</svg>
	</div>
	<ul role="list">
		{#each days as day (day.key)}
			{const isOpen = $derived(opened === day.key)}
			<li class={{ past: day.past }}>
				<button type="button" class="day" aria-expanded={isOpen} onclick={() => (opened = isOpen ? '' : day.key)}>
					<span aria-hidden="true">{day.short} {#if day.number}<span class="number">{day.number}</span>{/if}</span><span class="visually-hidden">{day.name}</span>
				</button>
				<DayBar
					day={day.hours}
					events={eventsOn(day.key)}
					brush={brush === 'clear' ? null : brush}
					{first}
					disabled={saved.busy}
					paint={(hours) => change(day, hours)}
					open={() => (opened = isOpen ? '' : day.key)}
				/>
				<p class="muted small number">{said(day.hours)}{#if day.own}<strong> · Only this day</strong>{/if}</p>
				{#if isOpen}
					<div class="more">
						<DayTimes day={day.hours} label={day.name} disabled={saved.busy} save={(hours) => change(day, hours)} />
						<div class="acts">
							{#if monday}
								<button type="button" class="button" disabled={saved.busy} onclick={() => change(day, { work: [], free: USUAL.free })}>Day off</button>
								{#if day.own}<button type="button" class="button" disabled={saved.busy} onclick={() => saved.hours([edit(day, null)], `${day.name} is a usual ${day.name.split(' ')[0]} again.`)}>Back to usual</button>{/if}
							{:else}
								<button type="button" class="button" disabled={saved.busy} onclick={() => copy(day, days.slice(0, 5), 'Monday to Friday')}>Copy to Mon – Fri</button>
								<button type="button" class="button" disabled={saved.busy} onclick={() => copy(day, days, 'every day')}>Copy to every day</button>
							{/if}
						</div>
					</div>
				{/if}
			</li>
		{/each}
	</ul>
</section>
<p class="muted small">
	Draw on a day, or tap it for exact times. Sjel plans tasks only into free time, around your events.
	{#if monday}A change here counts only for that date.{#if agenda.message}{' '}{agenda.message}{/if}{/if}
</p>
<Notice {saved} />

<style>
	.segments {
		justify-self: start;
	}
	fieldset {
		margin: 0;
		border: 0;
	}
	fieldset label {
		gap: 0.4375rem;
	}
	fieldset i {
		width: 0.875rem;
		height: 0.875rem;
		border-radius: 0.25rem;
	}
	i.work {
		background: var(--accent);
	}
	i.free {
		background: var(--accent-soft);
		box-shadow: inset 0 0 0 1.5px var(--accent);
	}
	.head {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem 1rem;
	}
	.scale,
	li {
		--name: 3.75rem;
	}
	.scale {
		display: grid;
		padding-left: calc(var(--name) + 0.5rem);
	}
	.scale svg {
		width: 100%;
		height: 1.25rem;
		fill: var(--muted);
		font-size: 0.75rem;
	}
	ul {
		display: grid;
		gap: 0.625rem;
	}
	li {
		display: grid;
		grid-template-columns: var(--name) minmax(0, 1fr);
		align-items: center;
		gap: 0.1875rem 0.5rem;
	}
	li > :is(p, .more) {
		grid-column: 2;
	}
	.past {
		opacity: 0.6;
	}
	.day {
		min-height: 2.75rem;
		padding: 0;
		border: 0;
		background: none;
		color: var(--text);
		font: inherit;
		font-weight: 620;
		text-align: left;
		cursor: pointer;
	}
	.day[aria-expanded='true'] {
		color: var(--accent);
	}
	strong {
		font-weight: 600;
	}
	.more {
		display: grid;
		gap: 0.75rem;
		padding: 0.5rem 0 0.75rem;
	}
	.acts {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	@media (width < 40rem) {
		.scale,
		li {
			--name: 3.25rem;
		}
		li > .more {
			grid-column: 1 / -1;
		}
	}
</style>
