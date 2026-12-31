<script lang="ts" module>
	import type { Item, Shape } from '#lib/calendar/timeline.js';

	export type Lane = {
		kind: string;
		title: string;
		shape: Shape;
		items: Item[];
		rows?: string[];
		note: string;
		/** What the lane knows about the week of this Monday. */
		known: (monday: number) => boolean | 'ok' | 'reading' | 'failed';
	};
</script>

<script lang="ts">
	import { tick, untrack } from 'svelte';
	import { dateOf, layLane, mondayOf, NEAR, whenOf, type Mark } from '#lib/calendar/timeline.js';
	import { dayOfMonth, formatRange, longDay, weekday } from '#lib/trips/time.js';

	type Props = {
		lanes: Lane[];
		/** The first day in sight, as a number of days since 1970. */
		first: number;
		days: number;
		now: number;
		onmove: (first: number) => void;
		onzoom: (by: 1 | -1) => void;
		ontoday: () => void;
	};
	/** Only the browser draws it, because the positions are styles of single elements. */
	let { lanes, first, days, now, onmove, onzoom, ontoday }: Props = $props();
	const id = $props.id();

	let view: HTMLElement;
	let width = $state(0);
	const day = $derived(width / days);
	const exact = $derived(days < 7);
	/** The page holds as many days before and after the ones in sight. The browser scrolls over them, and then `base` follows. */
	let base = $state(untrack(() => first - days));
	const end = $derived(base + 3 * days);
	const x = (at: number) => `${(at - base) * day}px`;

	// --- Days ---
	const weekly = $derived(days > 42);
	const ticks = $derived.by(() => {
		const from = weekly ? mondayOf(base) : base;
		const step = weekly ? 7 : 1;
		return Array.from({ length: Math.ceil((end - from) / step) }, (_, i) => from + i * step);
	});
	const today = $derived(Math.floor(now));
	const isWeekend = (at: number) => at - mondayOf(at) > 4;
	const weeks = $derived(Array.from({ length: Math.ceil((end - mondayOf(base)) / 7) }, (_, i) => mondayOf(base) + i * 7));
	const monthName = new Intl.DateTimeFormat('en-GB', { timeZone: 'UTC', month: 'long', year: 'numeric' });
	const months = $derived.by(() => {
		const found: { from: number; until: number; name: string }[] = [];
		for (let at = base; at < end; at++) {
			const name = monthName.format(Date.parse(dateOf(at)));
			const last = found.at(-1);
			if (last?.name === name) last.until = at + 1;
			else found.push({ from: at, until: at + 1, name });
		}
		return found;
	});

	// --- Lanes ---
	const PAD = 10;
	const placed = $derived(
		lanes.map((lane) => {
			const items = days <= NEAR ? lane.items : lane.items.filter(({ part }) => !part);
			const { marks, tracks, height, rows } = layLane(items, lane.shape, { first: base, last: end, day, exact }, lane.rows);
			const top = rows.length ? 34 : PAD;
			return {
				...lane, marks, height, rows, top,
				tall: Math.max(rows.length ? 0 : 56, top + tracks * height + PAD),
				late: lane.items.filter(({ state, from }) => state === 'late' && from < first).length,
				gaps: weeks.map((monday) => ({ monday, state: lane.known(monday) })).filter(({ state }) => state !== true && state !== 'ok'),
				// Tab goes to the first item from now on, and the arrow keys to the others.
				entry: (marks.find(({ item }) => item.until >= now && item.until > first) ?? marks.find(({ item }) => item.until > first) ?? marks.at(-1))?.item.key
			};
		})
	);
	/** Decided trips, over all lanes, so that an appointment on such a day stands out. */
	const away = $derived(lanes.filter(({ kind }) => kind === 'trips').flatMap(({ items }) => items.filter(({ part, state, from, until }) => !part && state !== 'open' && from < end && until > base)));

	// --- Moving ---
	/** The first day in sight with its fraction. It follows each scroll. */
	let at = untrack(() => first);
	/** Where the arrow keys go, while the browser still scrolls there. */
	let aim: number | null = null;
	let drawn = { days: 0, day: 0 };
	const holds = (start: number) => start >= base && start + days <= end;
	async function settle() {
		await tick();
		if (view) view.scrollLeft = (at - base) * day;
	}
	function glide(start: number) {
		const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
		view.scrollTo({ left: (start - base) * day, behavior: calm ? 'auto' : 'smooth' });
	}
	$effect(() => {
		const [start, length, scale] = [first, days, day];
		untrack(() => {
			if (!scale) return;
			const same = drawn.days === length && holds(start);
			if (same && drawn.day === scale) {
				if (Math.round(at) !== start) glide(start);
				return;
			}
			if (!same) [at, base] = [start, start - length];
			drawn = { days: length, day: scale };
			void settle();
		});
	});
	function scrolled() {
		if (day) at = base + view.scrollLeft / day;
		close();
		if (!('onscrollend' in window)) {
			clearTimeout(pause);
			pause = setTimeout(rest, 120);
		}
	}
	let pause: ReturnType<typeof setTimeout> | undefined;
	function rest() {
		aim = null;
		const start = Math.round(at);
		if (Math.abs(start - (base + days)) > days / 2) {
			base = start - days;
			void settle();
		}
		if (start !== first) onmove(start);
		void tick().then(() => reached && show(reached.link, reached.item));
	}
	function step(by: number) {
		aim = (aim ?? Math.round(at)) + by;
		if (holds(aim)) glide(aim);
		else onmove(aim);
	}
	function pressed(event: KeyboardEvent) {
		if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey && event.key !== '+') return;
		if (event.key === 'Escape') return void ((reached = null), hide());
		const back = event.key === 'ArrowLeft' || event.key === 'PageUp';
		const link = event.target instanceof Element ? event.target.closest<HTMLElement>('a[data-item]') : null;
		if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
			if (link) {
				const all = [...link.closest('ul')!.querySelectorAll<HTMLElement>('a[data-item]')];
				all[all.indexOf(link) + (back ? -1 : 1)]?.focus();
			} else step((weekly ? 7 : 1) * (back ? -1 : 1));
		} else if (event.key === 'PageUp' || event.key === 'PageDown') step(back ? -days : days);
		else if (event.key === 'Home') ontoday();
		else if (event.key === '+' || event.key === '=') onzoom(-1);
		else if (event.key === '-') onzoom(1);
		else return;
		event.preventDefault();
	}

	// --- The card with the details ---
	let box: HTMLElement;
	let tip = $state<{ item: Item; left: number; top: number } | null>(null);
	let closing: ReturnType<typeof setTimeout> | undefined;
	const TIP = 272;
	/** The item that the keyboard is on. Its card stays, also during a scroll. */
	let reached: { link: HTMLElement; item: Item } | null = null;
	function focused(link: HTMLElement, { item }: Mark) {
		if (!link.matches(':focus-visible')) return;
		reached = { link, item };
		show(link, item);
	}
	function blurred() {
		reached = null;
		hide();
	}
	function show(link: HTMLElement, item: Item) {
		clearTimeout(closing);
		const [mark, frame, sight] = [link.getBoundingClientRect(), box.getBoundingClientRect(), view.getBoundingClientRect()];
		const left = Math.max(mark.left, sight.left) - frame.left;
		tip = { item, left: Math.max(0, Math.min(left, frame.width - TIP)), top: mark.top - frame.top };
	}
	function hide() {
		clearTimeout(closing);
		tip = null;
	}
	/** The scroll or the pointer is done with a card. The keyboard may still be on an item, and no later event would bring its card back. */
	function close() {
		if (reached) show(reached.link, reached.item);
		else hide();
	}
	/** The pointer can reach the card before it closes. */
	function leave() {
		clearTimeout(closing);
		closing = setTimeout(close, 150);
	}
</script>

<div class="timeline" bind:this={box}>
	<div class="names">
		{#each placed as lane (lane.kind)}
			<div class="name" style:height="{lane.tall}px">
				<h3 id="{id}-{lane.kind}">{lane.title}</h3>
				{#if lane.late}<a class="note" href="/tasks">{lane.late} overdue</a>{/if}
				{#if lane.note}<p class="note">{lane.note}</p>{/if}
				{#each lane.rows as { name, track } (name)}<span class="row muted" style:top="{lane.top + track * lane.height}px" style:line-height="{lane.height}px">{name}</span>{/each}
			</div>
		{/each}
	</div>
	<!-- A focus stop, so that the keyboard can move and zoom. -->
	<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
	<div
		class="view"
		role="group"
		aria-label="Timeline, {formatRange(dateOf(first), dateOf(first + days - 1))}"
		aria-describedby="{id}-keys"
		tabindex="0"
		bind:this={view}
		bind:clientWidth={width}
		onscroll={scrolled}
		onscrollend={rest}
		onkeydown={pressed}
	>
		{#if day}
			<div class={['scale', { hours: exact, weekly }]} style:width="{3 * width}px">
				<div class="back" aria-hidden="true">
					{#each weeks as monday (monday)}<span class="weekend" style:left={x(monday + 5)} style:width="{2 * day}px"></span>{/each}
					{#each away as trip (trip.key)}<span class="away" style:left={x(trip.from)} style:width="{(trip.until - trip.from) * day}px"></span>{/each}
				</div>
				<div class="months muted" aria-hidden="true">
					{#each months as month (month.from)}<span class="month" style:left={x(month.from)} style:width="{(month.until - month.from) * day}px"><span>{month.name}</span></span>{/each}
				</div>
				<!-- With the keyboard, Day and Week above lead to the same pages. -->
				<ol class="ticks" role="list" aria-label={weekly ? 'Weeks' : 'Days'}>
					{#each ticks as one (one)}
						<li class={{ today: weekly ? today >= one && today < one + 7 : one === today, week: !weekly && one === mondayOf(one), weekend: !weekly && isWeekend(one) }} style:left={x(one)} style:width="{(weekly ? 7 : 1) * day}px">
							<a tabindex="-1" href="/calendar?date={dateOf(one)}&view={weekly ? 'week' : 'day'}" aria-label="{weekly ? 'Week of ' : ''}{longDay(dateOf(one))}">
								{#if days <= NEAR}<span class="weekday">{weekday(dateOf(one))}</span>{/if}
								<span class="date number">{dayOfMonth(dateOf(one))}</span>
							</a>
							{#if exact}{#each [6, 12, 18] as hour (hour)}<span class="hour number" aria-hidden="true" style:left="{(hour / 24) * 100}%">{String(hour).padStart(2, '0')}</span>{/each}{/if}
						</li>
					{/each}
				</ol>
				{#each placed as lane (lane.kind)}
					<div class={['lane', lane.kind]} style:height="{lane.tall}px">
						{#each lane.gaps as { monday, state } (monday)}<span class={['unknown', { reading: state === 'reading' }]} aria-hidden="true" style:left={x(Math.max(monday, base))} style:width="{(Math.min(monday + 7, end) - Math.max(monday, base)) * day}px"></span>{/each}
						{#if lane.kind === 'homelab' && lane.rows.length}<p class="ahead muted" style:left={x(exact ? now : today + 1)}><span>Planned runs are not known</span></p>{/if}
						<ul role="list" aria-labelledby="{id}-{lane.kind}">
							{#each lane.marks as mark (mark.item.key)}
								{const { item } = $derived(mark)}
								<li style:left="{mark.left}px" style:top="{lane.top + mark.track * lane.height}px" style:width="{mark.width}px" style:height="{lane.height - 2}px">
									<a
										data-item
										class={[lane.shape, item.state, { past: item.until <= now, gone: item.until <= first, part: item.part }]}
										href={item.href}
										rel={item.href.startsWith('/') ? undefined : 'noreferrer'}
										tabindex={item.key === lane.entry ? 0 : -1}
										style:padding-left={mark.text === null ? undefined : `${mark.text}px`}
										onpointerenter={(event) => event.pointerType === 'mouse' && show(event.currentTarget, item)}
										onpointerleave={leave}
										onfocus={(event) => focused(event.currentTarget, mark)}
										onblur={blurred}
									>
										<span class="extent" style:width="{mark.bar}px"></span>
										<span class={mark.text === null ? 'visually-hidden' : ['text', { cut: mark.width === mark.bar }]}>{item.title}</span>
										<span class="visually-hidden">{whenOf(item)}{item.detail ? `, ${item.detail}` : ''}</span>
									</a>
								</li>
							{/each}
						</ul>
					</div>
				{/each}
				<span class="now" aria-hidden="true" style:left={x(now)}></span>
			</div>
		{/if}
	</div>
	{#if tip}
		<!-- The link says the same to a screen reader. -->
		<div class="tip" aria-hidden="true" style:left="{tip.left}px" style:top="{tip.top}px" onpointerenter={() => clearTimeout(closing)} onpointerleave={close}>
			<strong>{tip.item.title}</strong>
			<span class="number">{whenOf(tip.item)}</span>
			{#if tip.item.detail}<span class="muted">{tip.item.detail}</span>{/if}
		</div>
	{/if}
	<p class="visually-hidden" id="{id}-keys">Arrow keys move by a day, Page Up and Page Down by a screen, Home goes to today, plus and minus zoom.</p>
</div>

<style>
	.timeline {
		--head: 4.25rem;
		position: relative;
		display: grid;
		grid-template-columns: 8.5rem minmax(0, 1fr);
		border-radius: var(--radius);
		background: var(--card);
		box-shadow: var(--raise);
	}
	.names {
		padding-top: var(--head);
	}
	.name {
		position: relative;
		padding: 0.5rem 0.5rem 0 var(--inset);
		border-top: 1px solid var(--line);
	}
	h3 {
		font-size: 0.9375rem;
	}
	.note {
		display: block;
		color: var(--warn);
		font-size: 0.75rem;
		font-weight: 550;
		line-height: 1.3;
	}
	/* The rows of the lane follow below its name, so the note stands beside it. */
	.name:has(.row) .note {
		position: absolute;
		top: 0.6875rem;
		right: 0.375rem;
		max-width: 4rem;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.row {
		position: absolute;
		inset-inline: var(--inset) 0.25rem;
		overflow: hidden;
		font-size: 0.75rem;
		text-overflow: ellipsis;
		white-space: nowrap;
	}

	.view {
		overflow: auto hidden;
		overscroll-behavior-x: contain;
		border-left: 1px solid var(--line);
		border-start-end-radius: var(--radius);
		border-end-end-radius: var(--radius);
		scrollbar-width: none;
	}
	.view:focus-visible {
		outline-offset: -2px;
	}
	.scale {
		position: relative;
		overflow: clip;
	}
	.back span,
	.now,
	.unknown {
		position: absolute;
		inset-block: 0;
	}
	.back .weekend {
		background: light-dark(rgb(9 52 56 / 0.03), rgb(255 255 255 / 0.02));
	}
	.back .away {
		top: var(--head);
		background: color-mix(in oklab, var(--accent) 9%, transparent);
	}

	.months {
		position: relative;
		height: 1.75rem;
		font-size: 0.75rem;
		font-weight: 560;
	}
	.month {
		position: absolute;
		padding: 0.5rem 0.5rem 0;
		white-space: nowrap;
	}
	/* The name stays in sight while its month is. */
	.month span {
		position: sticky;
		left: 0.5rem;
	}
	.ticks {
		height: calc(var(--head) - 1.75rem);
	}
	.ticks li {
		position: absolute;
		top: 1.75rem;
		bottom: 0;
		border-left: 1px solid var(--line);
		pointer-events: none;
	}
	.ticks a {
		position: relative;
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 0.25rem;
		height: 2.25rem;
		color: var(--muted);
		font-size: 0.8125rem;
		text-decoration: none;
		pointer-events: auto;
	}
	.ticks a:hover {
		color: var(--text);
	}
	.date {
		display: grid;
		place-items: center;
		min-width: 1.5rem;
		height: 1.5rem;
		border-radius: 0.75rem;
		color: var(--text);
		font-weight: 620;
	}
	.today .date {
		background: var(--accent);
		color: var(--on-accent);
	}
	/* The number is the Monday of the week, not today. */
	.weekly .today .date {
		background: none;
		color: var(--accent);
	}
	.hours .ticks a {
		justify-content: start;
		padding-left: 0.5rem;
	}
	.hour {
		position: absolute;
		top: 0.5rem;
		bottom: 0;
		padding-left: 0.25rem;
		border-left: 1px dotted var(--line);
		color: var(--muted);
		font-size: 0.6875rem;
	}

	.lane {
		position: relative;
		border-top: 1px solid var(--line);
	}
	.unknown {
		background: repeating-linear-gradient(135deg, var(--fill-strong) 0 2px, transparent 2px 8px);
	}
	.unknown.reading {
		opacity: 0.4;
	}
	.ahead {
		position: absolute;
		top: 0.625rem;
		padding-left: 0.5rem;
		font-size: 0.75rem;
		white-space: nowrap;
	}
	.lane li {
		position: absolute;
	}
	.lane a {
		position: relative;
		display: flex;
		align-items: center;
		height: 100%;
		border-radius: 0.4375rem;
		color: var(--text);
		font-size: 0.8125rem;
		font-weight: 560;
		text-decoration: none;
	}
	.extent {
		position: absolute;
		inset: 0 auto 0 0;
		border-radius: 0.4375rem;
		background: color-mix(in oklab, var(--accent) 24%, transparent);
	}
	.text {
		position: sticky;
		left: 0.5rem;
		min-width: 0;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	/* In a short bar, an ellipsis takes the room of two letters. */
	.cut {
		text-overflow: clip;
	}
	/* Without its bar, the name would seem to belong to the first day in sight. */
	.gone:not(:focus-visible) .text {
		opacity: 0;
	}
	.lane a:hover .extent,
	.lane a:focus-visible .extent {
		background: color-mix(in oklab, var(--accent) 38%, transparent);
	}
	.lane a:focus-visible {
		z-index: 1;
		outline-offset: 1px;
	}
	.trips a:not(.part, .open) .extent {
		background: color-mix(in oklab, var(--accent) 38%, transparent);
	}
	.trips a:not(.part, .open):hover .extent {
		background: color-mix(in oklab, var(--accent) 50%, transparent);
	}
	/* Dashed is not decided, as on the map. */
	.lane .open .extent,
	.lane .open:hover .extent {
		border: 1.5px dashed color-mix(in oklab, var(--accent) 70%, transparent);
		background: none;
	}
	.lane .past:not(.dot, .ring, :hover, :focus-visible) .extent {
		background: var(--fill-strong);
	}
	.lane .past .text {
		color: var(--muted);
	}
	.lane .ring .extent {
		top: 50%;
		bottom: auto;
		aspect-ratio: 1;
		border: 2px solid var(--accent);
		border-radius: 50%;
		background: none;
		translate: 0 -50%;
	}
	.lane .ring:is(:hover, :focus-visible) .extent {
		background: color-mix(in oklab, var(--accent) 30%, transparent);
	}
	.lane .ring.late .extent {
		border-color: var(--danger);
		background: none;
	}
	.lane .ring.late .text {
		color: var(--text);
	}
	/* The whole width takes the pointer, and the dot is small. */
	.lane .dot .extent {
		background: none;
	}
	.dot .extent::before {
		content: '';
		position: absolute;
		inset: 50% auto auto 50%;
		width: 0.5rem;
		height: 0.5rem;
		border-radius: 50%;
		background: color-mix(in oklab, var(--accent) 60%, transparent);
		translate: -50% -50%;
	}
	.dot:is(:hover, :focus-visible) .extent::before {
		background: var(--accent);
	}
	.dot.missed .extent::before {
		border: 2px solid var(--warn);
		background: none;
	}
	.dot.failed .extent::before {
		border-radius: 0.125rem;
		background: var(--danger);
		rotate: 45deg;
	}
	.now {
		top: var(--head);
		border-left: 2px solid var(--danger);
		pointer-events: none;
	}

	.tip {
		position: absolute;
		z-index: 2;
		display: grid;
		width: max-content;
		max-width: 17rem;
		padding: 0.5rem 0.75rem;
		border-radius: var(--radius-small);
		background: var(--surface);
		box-shadow: var(--shadow);
		font-size: 0.8125rem;
		overflow-wrap: anywhere;
		translate: 0 calc(-100% - 0.375rem);
	}
	@media (forced-colors: active) {
		.extent,
		.dot .extent::before {
			border: 1px solid CanvasText;
		}
		.now {
			border-color: Highlight;
		}
	}
</style>
