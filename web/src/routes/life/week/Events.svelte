<script lang="ts">
	import type { Saved } from '#lib/life/saved.svelte.js';
	import type { CardOf } from '#lib/server/life/cards.js';
	import { formatRange, shortDay } from '#lib/trips/time.js';

	type Event = CardOf<'events'>['events'][number];
	let { events, saved }: { events: Event[]; saved: Saved } = $props();
	const LIMIT = 5;
	const ANSWERS = [['go', 'Go'], ['maybe', 'Maybe'], ['not', 'Not']] as const;

	const when = ({ day, until, time }: Event) => [!day ? 'No day yet' : until > day ? formatRange(day, until) : shortDay(day), time].filter(Boolean).join(', ');
	const answer = (event: Event, verdict: string, word: string) => saved.change('events', [{ ...event.record, values: { verdict } }], `${word}: “${event.name}”.`);
</script>

{#snippet list(rows: Event[])}
	<ul class="rows" role="list">
		{#each rows as event (event.href)}
			<li>
				<a class="name" href={event.href}>{event.name}</a>
				<p class="facts">
					<span>{when(event)}</span>
					{#if event.place}<span>{event.place}</span>{/if}
					{#if event.price}<span>{event.price}</span>{/if}
					{#if event.maybe}<span>Maybe so far</span>{/if}
					{#if event.page}<span><a href={event.page} rel="noreferrer">Its page</a></span>{/if}
				</p>
				<div class="answers" role="group" aria-label="Answers for {event.name}">
					{#each ANSWERS as [verdict, word] (verdict)}
						{#if verdict !== 'maybe' || !event.maybe}<button type="button" class="button" disabled={saved.busy} onclick={() => answer(event, verdict, word)}>{word}</button>{/if}
					{/each}
				</div>
			</li>
		{/each}
	</ul>
{/snippet}

{@render list(events.slice(0, LIMIT))}
{#if events.length > LIMIT}
	<details>
		<summary>{events.length - LIMIT} more</summary>
		{@render list(events.slice(LIMIT))}
	</details>
{/if}
