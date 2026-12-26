<script lang="ts">
	import { betweenItems, continuingStays, nightsWithoutStay } from '../insights.js';
	import { mainItems } from '../apply.js';
	import Icon from './Icon.svelte';
	import { nameOf, type TripView } from '../model.js';
	import { dayOfMonth, shortDay, weekday } from '../time.js';

	type Props = { view: TripView; open: string; today: string; onopen: (id: string) => void; onadd?: () => void };
	let { view, open, today, onopen, onadd }: Props = $props();
	const { plan } = $derived(view);
	const bare = $derived(new Set(nightsWithoutStay(plan)));
	const problems = $derived(
		plan.days.map((day) =>
			[bare.has(day) && 'No stay', [...betweenItems(plan, day).values()].some((b) => b.kind !== 'free') && 'Times overlap'].filter(Boolean).join(', ')
		)
	);

	/** What the day is about, in few words. */
	function gist(index: number): string {
		const day = plan.days[index]!;
		if (day.title) return day.title;
		const names = mainItems(day).filter((i) => i.kind !== 'note').map((i) => nameOf(i, view.places));
		return names.length ? names.slice(0, 2).join(', ') : continuingStays(plan, index).length ? 'Free' : 'Nothing planned';
	}
	/** Keeps the open day of the phone in sight, without moving the page. */
	const reveal = (active: boolean) => (button: HTMLElement) => {
		if (!active) return;
		const list = button.closest('ol')!;
		const by = button.offsetLeft - (list.clientWidth - button.offsetWidth) / 2;
		if (list.scrollWidth > list.clientWidth) list.scrollTo({ left: by, behavior: 'instant' });
	};
</script>

<nav aria-label="Days">
	<ol role="list">
		{#each plan.days as day, i (day.id)}
			<li>
				<button type="button" data-day={day.id} aria-current={day.id === open ? 'true' : undefined} class={{ today: day.date === today }} onclick={() => onopen(day.id)} {@attach reveal(day.id === open)}>
					<span class="date">
						<span class="week">{day.date ? weekday(day.date) : 'Day'}</span>
						<span class="number">{day.date ? dayOfMonth(day.date) : i + 1}</span>
					</span>
					<span class="gist">
						<span class="title">{gist(i)}</span>
						{#if problems[i]}<span class="problem">{problems[i]}</span>{/if}
					</span>
					{#if problems[i]}<span class="mark"><span class="visually-hidden">{problems[i]}</span></span>{/if}
					{#if day.date === today}<span class="visually-hidden">Today</span>{/if}
					{#if day.date}<span class="visually-hidden">{shortDay(day.date)}</span>{/if}
				</button>
			</li>
		{/each}
		{#if onadd}<li class="add"><button type="button" aria-label="Add a day" onclick={onadd}><Icon name="plus" /><span class="gist muted">Add a day</span></button></li>{/if}
	</ol>
</nav>

<style>
	ol {
		position: relative;
		display: flex;
		gap: 0.125rem;
		margin-inline: calc(-1 * var(--gutter));
		padding: 0.375rem var(--gutter);
		overflow-x: auto;
		scrollbar-width: none;
		overscroll-behavior-x: contain;
	}
	li {
		flex: 1 0 auto;
	}
	button {
		position: relative;
		display: grid;
		justify-items: center;
		width: 100%;
		min-width: 3rem;
		padding: 0.4375rem 0.25rem;
		border: 0;
		border-radius: var(--radius);
		background: none;
		cursor: pointer;
		transition: background-color var(--quick);
	}
	.date {
		display: grid;
		justify-items: center;
		line-height: 1.3;
	}
	.week {
		color: var(--muted);
		font-size: 0.75rem;
		font-weight: 500;
	}
	.number {
		font-size: 1.125rem;
		font-weight: 620;
	}
	.today .week,
	.today .number {
		color: var(--accent);
	}
	button[aria-current] {
		background: var(--accent);
	}
	button[aria-current] :is(.week, .number) {
		color: var(--on-accent);
	}
	button:global(.target) {
		background: var(--accent-soft);
		outline: 2px solid var(--accent);
		outline-offset: -2px;
	}
	.add {
		flex: none;
	}
	.add button {
		place-content: center;
		height: 100%;
		color: var(--muted);
	}
	.gist {
		display: none;
	}
	/* The strip has no room for the words. A screen reader gets them, and the open day shows them. */
	.mark {
		position: absolute;
		top: 0.375rem;
		right: calc(50% - 1.25rem);
		width: 0.4375rem;
		height: 0.4375rem;
		border-radius: 50%;
		background: var(--warn);
	}
	button[aria-current] .mark {
		background: var(--on-accent);
	}

	@media (width >= 56rem) {
		ol {
			flex-direction: column;
			margin-inline: -0.75rem;
			padding: 0;
			overflow: visible;
		}
		.add button {
			place-content: normal;
		}
		button {
			grid-template-columns: 2rem minmax(0, 1fr);
			align-items: center;
			justify-items: start;
			gap: 0.75rem;
			min-height: 3.5rem;
			padding: 0.4375rem 0.75rem;
			text-align: start;
		}
		.date {
			width: 2rem;
		}
		.gist {
			display: grid;
			min-width: 0;
			font-size: 0.875rem;
			line-height: 1.35;
		}
		.title {
			display: -webkit-box;
			overflow: hidden;
			color: var(--muted);
			-webkit-box-orient: vertical;
			-webkit-line-clamp: 2;
			line-clamp: 2;
		}
		.mark {
			display: none;
		}
		.problem {
			color: var(--warn);
			font-size: 0.8125rem;
		}
		button[aria-current] {
			background: var(--accent-soft);
		}
		button[aria-current] :is(.week, .number) {
			color: var(--accent);
		}
		button[aria-current] .title {
			color: var(--text);
			font-weight: 550;
		}
	}
	@media (hover: hover) {
		button:not([aria-current]):hover {
			background: light-dark(rgb(9 52 56 / 0.05), rgb(214 240 241 / 0.06));
		}
	}
</style>
