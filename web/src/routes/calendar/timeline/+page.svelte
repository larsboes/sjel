<script lang="ts">
	import { untrack } from 'svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { dateOf, dayNumber, leadOf, mondayOf, NEAR, point, USUAL, ZOOMS, zoomStart, type Entry } from '#lib/calendar/timeline.js';
	import { formatRange } from '#lib/trips/time.js';
	import AgendaState from '../AgendaState.svelte';
	import CalendarHead, { askedDate, FIRST, LAST } from '../CalendarHead.svelte';
	import DayList from './DayList.svelte';
	import { calendarItems, daysOf } from './events.js';
	import { Horizon } from './horizon.svelte.js';
	import Timeline, { type Lane } from './Timeline.svelte';

	let { data } = $props();
	const agenda = new Horizon();
	/** A phone gets a list by day. A page without scripts and the first drawing get it too. */
	const wide = new MediaQuery('width >= 56rem', false);
	let visible = $state<DocumentVisibilityState>();

	const now = $derived(point(Math.max(agenda.checked, data.now)));
	const today = $derived(Math.floor(now));
	const days = $derived(ZOOMS.find((zoom) => String(zoom.days) === page.url.searchParams.get('days'))?.days ?? USUAL);
	const asked = $derived(askedDate(page.url));
	const usualStart = (days: number) => (wide.current ? today - leadOf(days) : today);
	const first = $derived(asked ? dayNumber(asked) : usualStart(days));

	/** Today has no date in its address, so a saved page always opens at today. */
	function link(start: number, length = days): string {
		const inside = Math.min(Math.max(start, dayNumber(FIRST)), dayNumber(LAST));
		return `/calendar/timeline?${inside === usualStart(length) ? '' : `date=${dateOf(inside)}&`}days=${length}`;
	}
	const move = (start: number, length = days) => void goto(link(start, length), { replace: true, reset: false });
	const zoomTo = (length: number) => zoomStart(first, days, length, today);
	function zoom(by: 1 | -1) {
		const next = ZOOMS[ZOOMS.findIndex((one) => one.days === days) + by];
		if (next) move(zoomTo(next.days), next.days);
	}

	$effect(() => {
		if (visible === 'visible') return untrack(() => agenda.open());
	});
	/** A short view also reads the week before and after, so that a small move shows no gap. */
	const mondays = $derived.by(() => {
		const shown = Array.from({ length: Math.ceil((first + days - mondayOf(first)) / 7) }, (_, i) => mondayOf(first) + i * 7);
		return days <= NEAR && wide.current ? [...shown, shown.at(-1)! + 7, shown[0]! - 7] : shown;
	});
	$effect(() => {
		const wanted = mondays;
		if (visible === 'visible') untrack(() => agenda.want(wanted));
	});

	const chosen = $derived(agenda.selected.length > 0 || !agenda.calendars.length);
	const events = $derived(chosen ? calendarItems((agenda.schedule?.days ?? []).map((day) => ({ date: day.date, events: agenda.events(day) }))) : []);
	const read = $derived(daysOf(agenda.schedule));
	const inSight = $derived(mondays.filter((monday) => monday < first + days && monday + 7 > first));
	const failed = $derived(inSight.filter((monday) => agenda.stateOf(monday) === 'failed').length);
	const calendarNote = $derived(!chosen ? 'None selected' : failed ? (failed < inSight.length ? 'Partly unavailable' : 'Unavailable') : agenda.missing.length ? 'Incomplete' : '');
	const lanes = $derived<Lane[]>([
		{ kind: 'calendar', title: 'Calendar', shape: 'bar', items: events, note: calendarNote, known: (monday) => chosen && agenda.stateOf(monday) },
		{ kind: 'trips', title: 'Trips', shape: 'bar', items: data.trips.items, note: data.trips.note, known: () => data.trips.known },
		{ kind: 'tasks', title: 'Tasks', shape: 'ring', items: data.tasks.items, note: data.tasks.note, known: () => data.tasks.known },
		{ kind: 'homelab', title: 'Homelab', shape: 'dot', items: data.jobs.items, rows: data.jobs.rows, note: data.jobs.note, known: () => data.jobs.known }
	]);
	/** A job that went well is no news, so the list leaves it out. */
	const entries = $derived(
		lanes.flatMap(({ kind, items }) => items.filter((item) => kind !== 'homelab' || item.state).map((item): Entry => ({ ...item, kind })))
	);
	/** Only with every source, a day without an entry is a free day. */
	const knows = (day: number) => read.has(day) && chosen && !agenda.missing.length && data.trips.known && data.tasks.known;
	/** The list has no lanes that could say it. */
	const notes = $derived(lanes.filter(({ note }) => note).map(({ title, note }) => `${title}: ${note}`).join(' · '));
	const range = $derived(formatRange(dateOf(first), dateOf(first + days - 1)));
	const label = $derived(ZOOMS.find((one) => one.days === days)!.label);
</script>

<svelte:head><title>Timeline · Calendar · Sjel</title></svelte:head>
<svelte:document bind:visibilityState={visible} />

<CalendarHead
	view="timeline"
	date={asked}
	selected={dateOf(asked ? first : today)}
	{range}
	step={label === 'Quarter' ? 'quarter' : label}
	action="/calendar/timeline"
	keep={['days', String(days)]}
	moves={[link(first - days), link(usualStart(days)), link(first + days)]}
>
	<nav class="segments zoom" aria-label="Zoom" data-sveltekit-reset="false">
		{#each ZOOMS as one (one.days)}
			<a aria-current={one.days === days ? 'true' : undefined} href={link(zoomTo(one.days), one.days)}>{one.label}</a>
		{/each}
	</nav>
</CalendarHead>

{#if wide.current}
	<Timeline {lanes} {first} {days} {now} onmove={move} onzoom={zoom} ontoday={() => move(usualStart(days))} />
{:else}
	{#if notes}<p class="old small" role="status">{notes}</p>{/if}
	<div class="list"><DayList {entries} {first} {days} {today} {knows} reading={inSight.some((monday) => agenda.stateOf(monday) === 'reading')} /></div>
{/if}
<div><AgendaState {agenda} /></div>
<p class="muted small">Berlin time.</p>

<style>
	.zoom {
		margin-inline-start: auto;
	}
	.old {
		color: var(--warn);
		font-weight: 550;
	}
	/* The scale needs the width of the screen, so it comes after the first drawing. Until then, the list keeps its place empty. */
	@media (width >= 56rem) and (scripting: enabled) {
		.list,
		.old {
			visibility: hidden;
		}
	}
	@media (width < 40rem) {
		.zoom {
			width: 100%;
			margin: 0;
		}
		.zoom a {
			flex: 1;
			justify-content: center;
			padding-inline: 0.25rem;
		}
	}
</style>
