<script lang="ts">
	import { page } from '$app/state';
	import { addDays, formatRange, longDay } from '#lib/trips/time.js';
	import CalendarHead, { askedDate } from './CalendarHead.svelte';
	import Schedule from './Schedule.svelte';

	let { data } = $props();
	const selected = $derived(askedDate(page.url) ?? data.today);
	const week = $derived(page.url.searchParams.get('view') === 'week');
	const monday = $derived(addDays(selected, -((new Date(selected).getUTCDay() + 6) % 7)));
	const start = $derived(week ? monday : selected);
	const days = $derived(week ? 7 : 1);
	const view = $derived(week ? 'week' : 'day');
	const link = (date: string) => `/calendar?date=${date}&view=${view}`;
	const range = $derived(week ? formatRange(start, addDays(start, days - 1)) : longDay(start));
</script>

<svelte:head><title>Calendar · Sjel</title></svelte:head>

<CalendarHead {view} date={selected} {selected} {range} step={view} action="/calendar" keep={['view', view]} moves={[link(addDays(selected, -days)), link(data.today), link(addDays(selected, days))]} />
<Schedule {start} {days} hours={data.hours} />
<p class="muted small">Berlin time · <a href="/calendar/hours?week={monday}">Edit hours</a>. Change the events in <a href="https://calendar.google.com/calendar/" rel="noreferrer">Google Calendar</a>.</p>
