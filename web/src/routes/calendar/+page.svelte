<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { addDays, formatRange, isDate, longDay } from '#lib/trips/time.js';
	import Schedule from './Schedule.svelte';

	let { data } = $props();
	const [FIRST, LAST] = ['2001-01-01', '2099-12-31'];
	const selected = $derived.by(() => {
		const date = page.url.searchParams.get('date');
		return isDate(date) && date >= FIRST && date <= LAST ? date : data.today;
	});
	const week = $derived(page.url.searchParams.get('view') === 'week');
	const monday = $derived(addDays(selected, -((new Date(selected).getUTCDay() + 6) % 7)));
	const start = $derived(week ? monday : selected);
	const days = $derived(week ? 7 : 1);
	const link = (date: string, wide = week) => `/calendar?date=${date}&view=${wide ? 'week' : 'day'}`;
	const range = $derived(week ? formatRange(start, addDays(start, days - 1)) : longDay(start));

	let field: HTMLInputElement;
	/** The picker is open. A typed date is only complete after Return, because each digit changes the field. */
	let picking = false;
	function choose() {
		picking = true;
		try {
			field.showPicker();
		} catch {
			// Without a picker, the field itself takes the date.
			picking = false;
			field.focus();
		}
	}
	function typed(event: KeyboardEvent) {
		picking = false;
		const { key: pressed } = event;
		if (pressed !== 'Enter') return;
		// A date field does not send its form by itself in every browser.
		event.preventDefault();
		field.form!.requestSubmit();
	}
	function picked() {
		if (!picking || !field.value || !field.validity.valid) return;
		picking = false;
		void goto(link(field.value), { reset: false });
	}
</script>

<svelte:head><title>Calendar · Sjel</title></svelte:head>

<header class="page-head" data-wide>
	<h1>Calendar</h1>
	<nav class="segments" aria-label="View" data-sveltekit-reset="false">
		<a aria-current={!week ? 'page' : undefined} href={link(selected, false)}>Day</a>
		<a aria-current={week ? 'page' : undefined} href={link(selected, true)}>Week</a>
	</nav>
</header>
<div class="bar">
	<nav aria-label="Days" data-sveltekit-reset="false">
		<a class="button icon" aria-label="Previous {week ? 'week' : 'day'}" href={link(addDays(selected, -days))}>
			<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M14.500 6 8.500 12l6 6" /></svg>
		</a>
		<a class="button" href={link(data.today)}>Today</a>
		<a class="button icon" aria-label="Next {week ? 'week' : 'day'}" href={link(addDays(selected, days))}>
			<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M9.500 6l6 6-6 6" /></svg>
		</a>
	</nav>
	<h2 aria-live="polite">
		<button type="button" class="button quiet" aria-haspopup="dialog" onclick={choose}>
			{range}<span class="visually-hidden">, choose another date</span>
			<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="m7 10 5 5 5-5" /></svg>
		</button>
	</h2>
	<!-- The picker of the browser opens from here. With Tab the field appears, to type a date and press Return. -->
	<form action="/calendar" method="get" data-sveltekit-reset="false" onsubmit={() => (picking = false)}>
		<input type="hidden" name="view" value={week ? 'week' : 'day'} />
		<input
			bind:this={field}
			class="input"
			type="date"
			name="date"
			aria-label="Go to date"
			value={selected}
			min={FIRST}
			max={LAST}
			required
			onpointerdown={() => (picking = true)}
			onkeydown={typed}
			onchange={picked}
			onblur={() => (field.value = selected)}
		/>
	</form>
</div>
<Schedule {start} {days} />
<p class="muted small">Berlin time. Change the events in <a href="https://calendar.google.com/calendar/" rel="noreferrer">Google Calendar</a>.</p>

<style>
	.bar,
	.bar nav {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
	}
	.bar {
		position: relative;
		gap: 0.75rem;
		margin-top: -0.75rem;
	}
	h2 {
		min-width: 0;
	}
	h2 .button {
		gap: 0.25rem;
		padding-inline: 0.625rem 0.5rem;
		color: var(--text);
		font-size: 1.25rem;
		font-weight: 660;
		letter-spacing: -0.012em;
	}
	h2 svg {
		color: var(--muted);
	}
	/* The picker opens at the field, so the field stays below the dates while it is not in use. */
	form {
		position: absolute;
		z-index: 2;
		inset: 100% auto auto 9rem;
	}
	.input {
		width: auto;
		box-shadow: var(--shadow);
	}
	form:not(:focus-within) {
		height: 0;
		overflow: hidden;
		opacity: 0;
		pointer-events: none;
	}
	@media (scripting: none) {
		form:not(:focus-within) {
			position: static;
			height: auto;
			opacity: 1;
			pointer-events: auto;
		}
	}
	@media (width < 40rem) {
		.bar {
			justify-content: space-between;
			gap: 0.5rem;
		}
		.bar nav {
			gap: 0;
		}
		.bar nav .button {
			padding-inline: 0.5rem;
		}
		h2 {
			order: -1;
		}
		h2 .button {
			margin-left: -0.625rem;
			font-size: 1.125rem;
		}
		form {
			inset-inline-start: 0;
		}
	}
</style>
