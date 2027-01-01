<script lang="ts">
	import { hoursOn, type Hours } from '#lib/hours.js';
	import { ZONE } from '#lib/overview-time.js';
	import { dayOfMonth, localTime, longDay, weekday } from '#lib/trips/time.js';
	import type { Agenda } from './agenda.svelte.js';
	import { blocks, DAY, hoursOf, minutes } from './week.js';

	/** A week with a column for each day. Only the browser draws it, because the positions are styles of single elements. */
	let { agenda, hours: own }: { agenda: Agenda; hours: Hours[] } = $props();
	const days = $derived(
		(agenda.schedule?.days ?? []).map((day) => {
			const events = agenda.events(day);
			return { date: day.date, work: hoursOn(own, day.date).work, whole: events.filter((e) => e.allDay), blocks: blocks(events, day.date) };
		})
	);
	const hours = $derived(hoursOf(days.flatMap((day) => day.blocks)));
	const span = $derived((hours.last - hours.first) * 60);
	const share = (minute: number) => `${((minute - hours.first * 60) / span) * 100}%`;
	const now = $derived(agenda.checked);
	const today = $derived(localTime(now, ZONE).date);
	const line = $derived(minutes(now, today));
</script>

<div class={['week', { busy: agenda.busy }]} aria-busy={agenda.busy} style:--hours={hours.last - hours.first}>
	<div class="hours" aria-hidden="true">
		{#each { length: hours.last - hours.first - 1 } as _, i (i)}
			<span style:top={share((hours.first + i + 1) * 60)}>{String(hours.first + i + 1).padStart(2, '0')}:00</span>
		{/each}
	</div>
	{#each days as day, i (day.date)}
		<section class={{ today: day.date === today, weekend: i > 4 }}>
			<h3>
				<a href="/calendar?date={day.date}" aria-label={longDay(day.date)}>
					<span>{weekday(day.date)}</span> <span class="number date wide-type">{dayOfMonth(day.date)}</span>
				</a>
			</h3>
			<ul class="whole" role="list" aria-label="All day">
				{#each day.whole as event, n (n)}
					<li>{#if event.url}<a href={event.url} rel="noreferrer">{event.title}</a>{:else}{event.title}{/if}</li>
				{/each}
			</ul>
			<ul class="timed" role="list">
				{#each day.work as [from, until] (from)}
					{const [top, end] = $derived([Math.max(from, hours.first * 60), Math.min(until, hours.last * 60)])}
					{#if end > top}<li class="work" style:top={share(top)} style:height={`${((end - top) / span) * 100}%`}><span class="visually-hidden">Work</span></li>{/if}
				{/each}
				{#each day.blocks as { event, from, until, lane, lanes }, n (n)}
					{const [begin, end] = $derived(lanes > 1 ? event.when.split(' – ') : [event.when])}
					<li
						class={{ past: event.until <= now, short: until - from < 50, narrow: lanes > 1 }}
						title="{event.when} {event.title} ({event.names.join(', ')})"
						style:top={share(from)}
						style:height={`${((until - from) / span) * 100}%`}
						style:left={`${(lane / lanes) * 100}%`}
						style:width={`${100 / lanes}%`}
					>
						<div>
							{#if event.url}<a href={event.url} rel="noreferrer">{event.title}</a>{:else}<span class="title">{event.title}</span>{/if}
							<span class="when number">{begin}{#if end}<span class="visually-hidden"> – {end}</span>{/if}</span>
						</div>
					</li>
				{/each}
				{#if day.date === today && line >= hours.first * 60 && line < Math.min(DAY, hours.last * 60)}
					<li class="now" aria-hidden="true" style:top={share(line)}></li>
				{/if}
			</ul>
		</section>
	{/each}
</div>

<style>
	.week {
		--hour: 3.25rem;
		display: grid;
		grid-template-columns: 3.25rem repeat(7, minmax(0, 1fr));
		grid-template-rows: auto auto calc(var(--hours) * var(--hour));
		border-radius: var(--radius);
		background: var(--card);
		box-shadow: var(--raise);
		transition: opacity var(--quick);
	}
	.busy {
		opacity: 0.55;
	}
	.hours {
		position: relative;
		grid-row: 3;
		color: var(--muted);
		font-size: 0.75rem;
		font-variant-numeric: tabular-nums;
	}
	.hours span {
		position: absolute;
		right: 0.5rem;
		translate: 0 -50%;
	}
	section {
		display: grid;
		grid-row: 1 / 4;
		grid-template-rows: subgrid;
		border-left: 1px solid var(--line);
	}
	.weekend {
		background: light-dark(rgb(9 52 56 / 0.02), rgb(255 255 255 / 0.015));
	}
	section:last-child {
		border-start-end-radius: var(--radius);
		border-end-end-radius: var(--radius);
	}
	h3 {
		padding: 0.5rem;
		font-size: 0.8125rem;
		font-weight: 560;
	}
	h3 a {
		display: flex;
		align-items: center;
		justify-content: space-between;
		color: var(--muted);
		text-decoration: none;
	}
	h3 a:hover {
		color: var(--text);
	}
	.date {
		display: grid;
		place-items: center;
		min-width: 2rem;
		height: 2rem;
		border-radius: 1rem;
		color: var(--text);
		font-size: 1.0625rem;
		font-weight: 680;
	}
	.today h3 a {
		color: var(--accent);
	}
	.today .date {
		background: var(--accent);
		color: var(--on-accent);
	}
	.whole {
		display: grid;
		align-content: start;
		gap: 0.125rem;
		padding: 0 0.1875rem 0.375rem;
	}
	.whole li {
		padding: 0.125rem 0.375rem;
		border-radius: 0.375rem;
		background: var(--fill-strong);
		font-size: 0.8125rem;
		font-weight: 560;
		overflow-wrap: anywhere;
	}
	.whole a {
		color: inherit;
	}
	.timed {
		position: relative;
		border-top: 1px solid var(--line);
		background: repeating-linear-gradient(to bottom, transparent 0 calc(var(--hour) - 1px), var(--line) calc(var(--hour) - 1px) var(--hour));
	}
	.timed li {
		position: absolute;
		padding: 0.0625rem 0.125rem;
	}
	/* Work hours are the ground behind the events. */
	.timed .work {
		inset-inline: 0;
		background: var(--fill);
		pointer-events: none;
	}
	.timed div {
		height: 100%;
		padding: 0.25rem 0.4375rem;
		border-radius: 0.5rem;
		background: var(--accent-soft);
		font-size: 0.8125rem;
		line-height: 1.3;
		overflow: hidden;
	}
	.timed :is(a, .title) {
		display: block;
		color: light-dark(#084e54, #a8e9ea);
		font-weight: 620;
		overflow-wrap: break-word;
		hyphens: auto;
		text-decoration: none;
	}
	/* Beside another event there is no room for a long word. The block cuts it, because a word in two parts reads badly. */
	.narrow div {
		padding-inline: 0.25rem 0;
	}
	.narrow :is(a, .title) {
		overflow-wrap: normal;
		hyphens: manual;
		font-size: 0.75rem;
		letter-spacing: -0.015em;
	}
	/* The whole block opens the event. */
	.timed a::after {
		content: '';
		position: absolute;
		inset: 0;
	}
	.timed a:focus-visible {
		outline: none;
	}
	.timed li:has(a:focus-visible) div {
		outline: 2px solid var(--accent);
	}
	.timed li:has(a:hover) div {
		background: color-mix(in oklab, var(--accent-soft), var(--accent) 14%);
	}
	.short :is(a, .title) {
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.when {
		display: block;
		overflow: hidden;
		color: var(--text);
		font-size: 0.75rem;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.past div {
		background: var(--fill);
	}
	.past :is(a, .title, .when) {
		color: var(--muted);
	}
	.timed .now {
		z-index: 1;
		width: 100%;
		height: 0;
		padding: 0;
		border-top: 2px solid var(--danger);
	}
	.now::before {
		content: '';
		position: absolute;
		top: -0.3125rem;
		left: -0.25rem;
		width: 0.5rem;
		height: 0.5rem;
		border-radius: 50%;
		background: var(--danger);
	}
</style>
