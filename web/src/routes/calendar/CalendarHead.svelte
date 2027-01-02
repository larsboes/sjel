<script lang="ts" module>
	export const [FIRST, LAST] = ['2001-01-01', '2099-12-31'];
	/** The date in the address, or null when it has none that the calendar can show. */
	export function askedDate({ searchParams }: { searchParams: Pick<URLSearchParams, 'get'> }): string | null {
		const date = searchParams.get('date');
		return isDate(date) && date >= FIRST && date <= LAST ? date : null;
	}
</script>

<script lang="ts">
	import type { Snippet } from 'svelte';
	import { goto } from '$app/navigation';
	import { isDate } from '#lib/trips/time.js';

	type Props = {
		view: 'day' | 'week' | 'hours' | 'timeline';
		/** The first shown date, which another view opens with. Null is today. */
		date: string | null;
		/** The date in the field. */
		selected: string;
		range: string;
		/** What one step is, such as `week`. */
		step: string;
		/** A date before, today and a date after. */
		moves: [before: string, today: string, after: string];
		/** Where the form of the date goes, with what stays in the address. */
		action: string;
		keep: [name: string, value: string];
		children?: Snippet;
	};
	let { view, date, selected, range, step, moves, action, keep, children }: Props = $props();
	const asked = $derived(date ? `date=${date}&` : '');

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
		void goto(`${action}?date=${field.value}&${keep.join('=')}`, { reset: false });
	}
</script>

<header class="page-head" data-wide>
	<h1>Calendar</h1>
	<nav class="segments" aria-label="View" data-sveltekit-reset="false">
		<a aria-current={view === 'day' ? 'page' : undefined} href="/calendar?{asked}view=day">Day</a>
		<a aria-current={view === 'week' ? 'page' : undefined} href="/calendar?{asked}view=week">Week</a>
		<a aria-current={view === 'hours' ? 'page' : undefined} href="/calendar/hours{date ? `?week=${date}` : ''}">Hours</a>
		<a aria-current={view === 'timeline' ? 'page' : undefined} href="/calendar/timeline{date ? `?date=${date}` : ''}">Timeline</a>
	</nav>
</header>
<div class="bar">
	<nav aria-label="Days" data-sveltekit-reset="false">
		<a class="button icon" aria-label="Previous {step}" href={moves[0]}>
			<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M14.500 6 8.500 12l6 6" /></svg>
		</a>
		<a class="button" href={moves[1]}>Today</a>
		<a class="button icon" aria-label="Next {step}" href={moves[2]}>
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
	<form {action} method="get" data-sveltekit-reset="false" onsubmit={() => (picking = false)}>
		<input type="hidden" name={keep[0]} value={keep[1]} />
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
	{@render children?.()}
</div>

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
		z-index: 3;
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
		.bar > nav {
			gap: 0;
		}
		.bar > nav:first-child .button {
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
