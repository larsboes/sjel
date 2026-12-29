<script lang="ts">
	import { MediaQuery } from 'svelte/reactivity';
	import { formatClock, ZONE } from '#lib/overview-time.js';
	import { addDays, localTime, longDay } from '#lib/trips/time.js';
	import type { Agenda } from './calendar/agenda.svelte.js';
	import AgendaState from './calendar/AgendaState.svelte';
	import EventRow from './calendar/EventRow.svelte';
	import type { Shown } from './calendar/selection.js';
	import { hours, lane, type Entry } from './day.js';
	import type { Current } from './moment.js';

	/** Today on a scale of hours, and then the next day that has something. `lead` is what the area above shows already. */
	let { agenda, trip, today, now, lead }: { agenda: Agenda; trip: Current | null; today: string; now: number; lead: Shown | undefined } = $props();
	const MOST = 5;
	const wide = new MediaQuery('width >= 56rem', false);
	let width = $state(0);

	const same = (event: Shown) => !!lead && event.from === lead.from && event.until === lead.until && event.title === lead.title;
	const days = $derived((agenda.schedule?.days ?? []).map((day) => ({ date: day.date, events: agenda.events(day) })));
	const events = $derived(days.find((day) => day.date === today)?.events ?? []);
	const whole = $derived(events.filter((event) => event.allDay));
	const rest = $derived(events.filter((event) => event.until > now && !same(event)).slice(0, MOST));
	const later = $derived(
		days.map(({ date, events }) => ({ date, events: events.filter((event) => !same(event)) })).find((day) => day.date > today && day.events.length)
	);
	const known = $derived(agenda.schedule && (agenda.selected.length || !agenda.calendars.length));

	const planned = $derived(
		known ? events.filter((event) => !event.allDay).map((event): Entry => ({ name: event.title, start: event.from, end: event.until, detail: event.names.join(', '), url: event.url })) : []
	);
	const stops = $derived((trip?.today?.stops ?? []).map((stop): Entry => ({ ...stop, detail: trip!.trip.title, url: null })));
	const scale = $derived(hours([planned, stops], today, now));
	const lanes = $derived(
		[{ name: 'Calendar', entries: planned }, ...(stops.length ? [{ name: 'Trip', entries: stops }] : [])].map(({ name, entries }) =>
			lane(name, entries, today, now, scale, width || 720)
		)
	);
	const at = (hour: number) => ((hour - scale.first) / (scale.last - scale.first)) * 100;
	const marks = $derived(Array.from({ length: scale.last - scale.first + 1 }, (_, i) => scale.first + i).filter((hour) => hour % (wide.current ? 2 : 4) === 0 && at(hour) < 97));
	const present = $derived.by(() => {
		const [hour, minute] = formatClock(now).split(':').map(Number);
		return at(hour! + minute! / 60);
	});
	/** The plan of the trip shows the time of its own zone, and this scale does not. */
	const elsewhere = $derived(!!stops.length && localTime(now, trip!.trip.timezone).time !== localTime(now, ZONE).time);
	const timeOf = ({ start, end }: Entry) => (end === null ? formatClock(start) : `${formatClock(start)} – ${formatClock(end)}`);
</script>

<div class="head">
	<h2><a href="/calendar">Today’s calendar</a></h2>
	<span class="small">{#if elsewhere}<span class="muted">Berlin time</span>{/if} <a href="/calendar?view=week">Week</a></span>
</div>
{#if known}
	{#if wide.current && whole.length}
		<ul class="whole small" role="list" aria-label="All day">
			{#each whole as event, i (i)}<li class="tag">{#if event.url}<a href={event.url} rel="noreferrer">{event.title}</a>{:else}{event.title}{/if}</li>{/each}
		</ul>
	{/if}
	<div class={['chart', { slim: !wide.current, named: lanes.length > 1 }]}>
		<div class="axis small muted number" aria-hidden="true">
			{#each marks as hour (hour)}<span style:left="{at(hour)}%">{String(hour).padStart(2, '0')}:00</span>{/each}
		</div>
		{#each lanes as { name, bars, rows }, i (name)}
			<div class="lane">
				{#if lanes.length > 1}<h3 class="small muted">{name}</h3>{/if}
				<!-- On a phone the bars are only a picture of the list below. -->
				<ol role="list" style:--rows={rows} aria-hidden={wide.current ? undefined : 'true'} bind:clientWidth={() => width, (value) => { if (!i) width = value ?? 0; }}>
					{#each marks as hour (hour)}<li class="line" style:left="{at(hour)}%" aria-hidden="true"></li>{/each}
					{#each bars as bar, j (j)}
						<li class={['entry', { past: bar.past }]} style:--row={wide.current ? bar.row : 0} title="{timeOf(bar)} {bar.name}{bar.detail && `, ${bar.detail}`}">
							<span class="bar" style:left="{bar.left}%" style:width="{bar.width}%"></span>
							{#if wide.current}
								<span class={['label small', { outside: 'right' in bar.label || bar.label.left !== bar.left }]} style:left={'left' in bar.label ? `${bar.label.left}%` : undefined} style:right={'right' in bar.label ? `${bar.label.right}%` : undefined}>
									<span class="number">{formatClock(bar.start)}</span>
									{#if bar.url}<a href={bar.url} rel="noreferrer">{bar.name}</a>{:else}<strong>{bar.name}</strong>{/if}
									{#if bar.end !== null}<span class="visually-hidden">until {formatClock(bar.end)}</span>{/if}
								</span>
							{/if}
						</li>
					{:else}
						<li class="free small muted">{agenda.missing.length ? 'Schedule incomplete' : 'No events today'}</li>
					{/each}
					<li class="present" style:left="{present}%" aria-hidden="true"></li>
				</ol>
			</div>
		{/each}
	</div>
	{#if !wide.current}
		{#if rest.length}
			<ul class="rows" role="list">
				{#each rest as event, i (i)}<EventRow {event} {now} />{/each}
			</ul>
		{:else}
			<p class="muted">{agenda.missing.length ? 'Schedule incomplete' : 'Nothing else today.'}</p>
		{/if}
	{/if}
	{#if later}
		<div class="later">
			<h3 class="muted small">{later.date === addDays(today, 1) ? 'Tomorrow' : longDay(later.date)}</h3>
			<ul class="rows" role="list">
				{#each later.events.slice(0, 3) as event, i (i)}<EventRow {event} {now} />{/each}
			</ul>
		</div>
	{/if}
{/if}
<AgendaState {agenda} />

<style>
	.head {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
	}
	h2 a {
		color: inherit;
		text-decoration: none;
	}
	h2 a:hover {
		color: var(--accent);
	}
	.whole {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.whole a {
		color: inherit;
	}

	.chart {
		--name: 0rem;
		--line-height: 1.875rem;
		padding-block: 0.25rem 0.5rem;
	}
	.chart.named {
		--name: 4.75rem;
	}
	.chart.slim {
		--line-height: 0.875rem;
	}
	.slim.named {
		--name: 4.25rem;
	}
	.axis {
		position: relative;
		height: 1.5rem;
		margin-left: var(--name);
	}
	.axis span {
		position: absolute;
		font-size: 0.75rem;
	}
	.lane {
		display: grid;
		grid-template-columns: var(--name) minmax(0, 1fr);
	}
	.lane ol {
		grid-column: 2;
		position: relative;
		height: calc(var(--rows) * var(--line-height) + 0.75rem);
		border-top: 1px solid var(--line);
	}
	.slim .lane ol {
		height: calc(var(--line-height) + 0.75rem);
	}
	.lane h3 {
		grid-column: 1;
		grid-row: 1;
		align-self: center;
		font-weight: 550;
	}
	.line,
	.present {
		position: absolute;
		inset-block: 0;
		width: 1px;
		background: var(--line);
	}
	.present {
		width: 2px;
		margin-left: -1px;
		border-radius: 1px;
		background: var(--accent);
	}
	.entry > span {
		position: absolute;
		top: calc(0.375rem + var(--row) * var(--line-height) + 0.125rem);
		height: calc(var(--line-height) - 0.25rem);
	}
	.bar {
		min-width: 0.25rem;
		border: 1px solid var(--accent);
		border-radius: 0.375rem;
		background: var(--accent-soft);
	}
	.past .bar {
		border-color: var(--control-line);
		background: var(--fill);
	}
	.label {
		display: flex;
		align-items: center;
		gap: 0.375rem;
		padding-inline: 0.5rem;
		white-space: nowrap;
	}
	/* Over the lines of the hours and of the present, which end softly beside the words. */
	.outside {
		z-index: 1;
		border-radius: 0.5rem;
		background: light-dark(rgb(250 253 253 / 0.86), rgb(23 35 38 / 0.86));
	}
	.label .number {
		color: var(--muted);
	}
	.label :is(a, strong) {
		color: var(--text);
		font-weight: 600;
		text-decoration: none;
	}
	.label a:hover {
		text-decoration: underline;
	}
	.past .label :is(a, strong) {
		color: var(--muted);
	}
	.free {
		position: absolute;
		inset: 0.375rem auto auto 0.5rem;
		line-height: var(--line-height);
	}
	.slim .free {
		display: none;
	}
	.later {
		display: grid;
		gap: 0.25rem;
	}
	@media (width >= 56rem) {
		.later .rows {
			display: grid;
			grid-template-columns: repeat(auto-fit, minmax(16rem, 1fr));
		}
		.later .rows > :global(li::before) {
			content: none;
		}
	}
</style>
