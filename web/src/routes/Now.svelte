<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';
	import { formatClock, ZONE } from '#lib/overview-time.js';
	import { untilText } from '#lib/trips/insights.js';
	import { localTime, shortDay } from '#lib/trips/time.js';
	import type { Agenda } from './calendar/agenda.svelte.js';
	import { isNear, type Current, type Moment } from './moment.js';

	/** What happens now or next. It is large only when it runs or is near. */
	let { first, trip, agenda, now }: { first: Moment | undefined; trip: Current | null; agenda: Agenda; now: number } = $props();
	const today = $derived(localTime(now, ZONE).date);
	const near = $derived(!!first && isNear(first, now));
	const plan = $derived(trip ? `/trips/${encodeURIComponent(trip.trip.id)}` : '');

	/** Only a stop belongs to the trip. An event of the calendar has no picture. */
	const picture = $derived(first?.kind === 'stop' ? (trip?.trip.picture ?? '') : '');

	const nameOf = (moment: Moment) => (moment.kind === 'stop' ? moment.stop.name : moment.event.title);
	/** Large, so without the zone. The line below names it when it is not Berlin. */
	const clockOf = (moment: Moment) => (moment.kind === 'stop' ? (moment.stop.time ?? '').slice(0, 5) : formatClock(moment.event.from));
	const dayOf = (moment: Moment) => {
		const date = moment.kind === 'stop' ? moment.stop.date : localTime(moment.event.from, ZONE).date;
		return date && date !== today ? shortDay(date) : '';
	};
	const untilOf = (moment: Moment) => {
		if (moment.running) return moment.kind === 'stop' ? `Until ${moment.stop.until}` : `Until ${formatClock(moment.event.until)}`;
		return moment.start === null ? 'Today, no time set' : untilText(moment.start, now);
	};
	const detailOf = (moment: Moment) => {
		if (moment.kind === 'event') return moment.event.names.join(' · ');
		const { route, until, time } = moment.stop;
		const arrives = !moment.running && until && route ? `Arrives ${until}` : '';
		return [route, (time ?? '').length > 5 ? `Leaves ${time}` : '', arrives].filter(Boolean).join(' · ');
	};
</script>

<section class={{ near, pictured: picture }} aria-labelledby="now">
	{#if picture}<Picture id={picture} large />{/if}
	<div class={['content', { pane: picture }]}>
		<h2 id="now">{first?.running ? 'Now' : 'Next'}{#if first}<span>{[dayOf(first), untilOf(first)].filter(Boolean).join(' · ')}</span>{/if}</h2>
		{#if first}
			<p class="what">
				{#if clockOf(first)}<span class="clock wide-type number">{clockOf(first)}</span>{/if}
				<strong>{nameOf(first)}</strong>
			</p>
			{#if detailOf(first)}<p class="soft detail">{detailOf(first)}</p>{/if}
			{#if first.kind === 'stop'}
				<p class="links">
					<a class="lead" href={plan}>Open today</a>
					{#if first.stop.directions}
						<a href={first.stop.directions.href} rel="noreferrer">Directions<span class="visually-hidden"> to {first.stop.directions.name} in Google Maps</span></a>
					{/if}
				</p>
			{:else if first.event.url}
				<p class="links"><a class="lead" href={first.event.url} rel="noreferrer">Open the event</a></p>
			{/if}
		{:else}
			<p class="what"><strong>{agenda.schedule ? 'The next seven days are free' : agenda.message || 'Reading the calendar…'}</strong></p>
		{/if}
	</div>
</section>

<style>
	/* One line of facts when nothing is near, on a phone two or three. */
	.content {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.125rem 1.25rem;
	}
	section {
		display: grid;
		align-items: center;
		min-height: 4.5rem;
		padding: 0.875rem clamp(1rem, 4vw, 1.5rem);
		border-radius: 1.5rem;
		background: var(--deep-paint);
		box-shadow: var(--deep-shadow);
		color: var(--on-deep);
	}
	h2 {
		display: flex;
		flex-wrap: wrap;
		gap: 0 0.75rem;
		font-size: 1rem;
	}
	h2 span,
	.soft {
		color: var(--on-deep-muted);
		font-weight: 500;
	}
	.what {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.75rem;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.clock,
	strong {
		font-size: 1.25rem;
		font-weight: 680;
		letter-spacing: -0.02em;
		line-height: 1.3;
	}
	.detail {
		font-size: 0.9375rem;
	}
	.links {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		margin-left: auto;
	}
	.near {
		padding-block: clamp(1rem, 3vw, 1.5rem);
	}
	.near .content {
		align-items: end;
		gap: 0.375rem 1.5rem;
	}
	.pictured {
		position: relative;
		align-items: end;
		min-height: min(20rem, 46svh);
		padding: 0.75rem;
		border-radius: 1.875rem;
		box-shadow: var(--raise);
	}
	.pictured .pane {
		position: relative;
		padding: 0.875rem 1.125rem 1rem;
	}
	.near :is(h2, .detail) {
		flex: 1 0 100%;
	}
	.near .what {
		flex: 1 1 60%;
		gap: 0 1.125rem;
	}
	.near .detail {
		order: 1;
	}
	.near .clock {
		font-size: clamp(2.5rem, 1.75rem + 3vw, 4rem);
		font-weight: 700;
		letter-spacing: -0.045em;
		line-height: 1.05;
	}
	.near strong {
		font-size: clamp(1.25rem, 1.1rem + 0.7vw, 1.625rem);
	}
	.links a {
		display: inline-flex;
		align-items: center;
		min-height: 2.75rem;
		padding: 0 1.125rem;
		border-radius: 2rem;
		background: var(--deep-fill);
		color: var(--on-deep);
		font-weight: 600;
		text-decoration: none;
		transition:
			background-color var(--quick),
			scale var(--spring);
	}
	.links a:active {
		scale: 0.96;
	}
	.links a:hover {
		background: rgb(255 255 255 / 0.2);
	}
	.links .lead {
		background: #ffffff;
		color: #083f45;
	}
	.links .lead:hover {
		background: #dff1f1;
	}
	.links a:focus-visible {
		outline-color: #ffffff;
	}
	@media (width < 56rem) {
		h2 {
			flex: 1 0 100%;
		}
		.links {
			margin-left: 0;
			padding-top: 0.375rem;
		}
	}
</style>
