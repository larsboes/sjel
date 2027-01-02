<script lang="ts">
	import { untrack } from 'svelte';
	import { formatDay } from '#lib/finance-format.js';
	import { capacity } from '#lib/life/capacity.js';
	import type { Hours } from '#lib/hours.js';
	import type { Saved } from '#lib/life/saved.svelte.js';
	import { formatClock } from '#lib/overview-time.js';
	import type { CardOf } from '#lib/server/life/cards.js';
	import { formatDuration, shortDay } from '#lib/trips/time.js';
	import { counted } from '#lib/ui/text.js';
	import { Agenda } from '../../calendar/agenda.svelte.js';
	import Tasks from './Tasks.svelte';

	/** `active`: the calendar is read while the card is on the screen, and never stored. */
	let { card, saved, active, hours }: { card: CardOf<'week'>; saved: Saved; active: boolean; hours: Hours[] } = $props();
	const agenda = new Agenda();
	$effect(() => {
		const { today } = card;
		if (active) return untrack(() => agenda.watch(today, 7, true));
	});
	const time = (minutes: number) => formatDuration(minutes * 60_000);
	const days = $derived(!agenda.busy && !agenda.oldFrom ? capacity(agenda.schedule, card.today, agenda.checked, card.load, hours) : null);
	const total = $derived(days?.at(-1));
	const gap = $derived(days?.find(({ short }) => short > 0));
	const planned = $derived(card.load.reduce((sum, { minutes }) => sum + (minutes ?? 0), 0));
	const missing = $derived(card.load.filter(({ minutes }) => minutes === null).length);
</script>

{#if card.load.length}
	<dl class="figures">
		<div><dt>Work</dt><dd>{planned ? time(planned) : missing ? 'Unknown' : '0 min'}</dd></div>
		<div><dt>Free time</dt><dd>{total ? time(total.available) : '–'}</dd></div>
	</dl>
	{#if gap}<p class="short">{time(gap.short)} too much by {shortDay(gap.date)}</p>{/if}
	<p class="small"><a href="/calendar/hours">Edit free hours</a></p>
	{#if !total}<p class="muted">{agenda.message || 'Free time needs seven current days from all calendars.'}</p>{/if}
	{#if missing}<p class="muted">{counted(missing, 'task')} without a time, so the work is more than this.</p>{/if}
{/if}
<Tasks tasks={card.tasks} projects={card.projects} {saved} estimate />
{#if days}
	<details>
		<summary>Day by day</summary>
		<ul class="small number bars" role="list">
			{const peak = $derived(Math.max(1, ...days.map((d) => Math.max(d.planned, d.available))))}
			{#each days as { date, planned, available, short } (date)}
				<li>
					<span>{shortDay(date)} · {time(planned)} due · {time(available)} free{short ? ` · ${time(short)} short` : ''}</span>
					<span class="meter" aria-hidden="true">
						<i class="free" style:width={`${Math.round((available / peak) * 100)}%`}></i>
						<i class={['due', { short: short > 0 }]} style:width={`${Math.round((planned / peak) * 100)}%`}></i>
					</span>
				</li>
			{/each}
		</ul>
		<p class="small muted">Added up through each day, with overdue work. Free time counts gaps of 30 minutes or more in your <a href="/calendar/hours">free hours</a>. Timed events of all calendars have a buffer of ten minutes. All-day events leave the day open.</p>
	</details>
{/if}
{#if card.later.length}
	<details>
		<summary>Later deadlines and film tasks without a date <span class="muted">{card.later.length}</span></summary>
		<Tasks tasks={card.later} {saved} />
	</details>
{/if}
<p class="small muted">
	<a href="/calendar">Google Calendar</a> · {agenda.checked && total ? `read ${formatClock(agenda.checked)}` : 'not read'}.
	Film index · {card.filmDate ? formatDay(card.filmDate) : 'no data'}. Link a task to a film in <a href="/explore">Explore</a>.
</p>

<style>
	.bars {
		display: grid;
		gap: 0.45rem;
	}
	.bars li {
		display: grid;
		gap: 0.2rem;
	}
	.meter {
		position: relative;
		display: grid;
		gap: 2px;
		height: 0.5rem;
		border-radius: 0.25rem;
		overflow: hidden;
		background: var(--fill);
	}
	.meter i {
		display: block;
		height: 100%;
		border-radius: 0.25rem;
	}
	.meter .free {
		background: var(--accent);
		opacity: 0.35;
	}
	.meter .due {
		background: var(--accent);
	}
	.meter .due.short {
		background: var(--danger);
	}
	.figures {
		background: var(--fill);
		box-shadow: none;
	}
	.short {
		color: var(--warn);
		font-weight: 600;
	}
	summary {
		line-height: var(--target);
		cursor: pointer;
	}
	li {
		line-height: 1.75rem;
	}
</style>
