<script lang="ts">
	import { dateOf, groupDays, timeOn, type Entry } from '#lib/calendar/timeline.js';
	import { formatRange, longDay, shortDay } from '#lib/trips/time.js';

	/** The timeline on a narrow screen: the days below each other, and free days in one line. */
	type Props = { entries: Entry[]; first: number; days: number; today: number; knows: (day: number) => boolean; reading: boolean };
	let { entries, first, days, today, knows, reading }: Props = $props();
	const groups = $derived(groupDays(entries, first, days, knows));
	const late = $derived(today >= first && today < first + days ? entries.filter(({ state, from }) => state === 'late' && from < first) : []);

	const KINDS: Record<string, string> = { trips: 'Trip', tasks: 'Task', homelab: 'Homelab' };
	function whenOf(entry: Entry, day: number): string {
		if (entry.timed) return timeOn(day, entry);
		if (entry.kind === 'tasks') return 'Due';
		return entry.until > day + 1 ? `Until ${shortDay(dateOf(entry.until - 1))}` : 'All day';
	}
	const aboutOf = ({ kind, detail, part }: Entry) => [part ? 'Journey' : KINDS[kind], detail].filter(Boolean).join(' · ');
	const spanOf = (from: number, until: number) => (until - from > 1 ? formatRange(dateOf(from), dateOf(until - 1)) : shortDay(dateOf(from)));
</script>

{#snippet row(entry: Entry, when: string)}
	<li class={['opens', entry.kind, entry.state]}>
		<span class="when number">{when}</span>
		<div>
			<a class="name" href={entry.href} rel={entry.href.startsWith('/') ? undefined : 'noreferrer'}>{entry.title}</a>
			<p class="muted small">{aboutOf(entry)}</p>
		</div>
	</li>
{/snippet}

<div class="days">
	{#if late.length}
		<section class="block">
			<h3>Overdue</h3>
			<ul class="rows" role="list">{#each late as entry (entry.key)}{@render row(entry, shortDay(dateOf(entry.from)))}{/each}</ul>
		</section>
	{/if}
	{#each groups as group (group.day)}
		{#if 'items' in group}
			<section class="block">
				<h3 class={{ today: group.day === today }}><a href="/calendar?date={dateOf(group.day)}&view=day">{group.day === today ? 'Today, ' : ''}{longDay(dateOf(group.day))}</a></h3>
				<ul class="rows" role="list">{#each group.items as entry (`${entry.kind} ${entry.key}`)}{@render row(entry, whenOf(entry, group.day))}{/each}</ul>
			</section>
		{:else}
			<p class="gap small">
				<span class="number">{spanOf(group.day, group.until)}</span>
				<span class="muted">{group.under || (group.known ? 'Nothing planned' : reading ? 'Reading the calendar…' : 'Not everything is known')}</span>
			</p>
		{/if}
	{/each}
</div>

<style>
	.days {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
	}
	h3 a {
		color: var(--text);
		text-decoration: none;
	}
	.today a {
		color: var(--accent);
	}
	li {
		display: grid;
		grid-template-columns: 6.25rem minmax(0, 1fr);
		gap: 0.75rem;
	}
	.when {
		padding-top: 0.0625rem;
		color: var(--muted);
		font-size: 0.9375rem;
	}
	.name,
	p {
		overflow-wrap: anywhere;
	}
	.late .when,
	.failed .when,
	.missed .when {
		color: var(--warn);
		font-weight: 550;
	}
	.gap {
		display: grid;
		grid-template-columns: 6.25rem minmax(0, 1fr);
		gap: 0.75rem;
		padding-inline: var(--inset);
	}
</style>
