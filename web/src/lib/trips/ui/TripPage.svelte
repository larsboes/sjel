<script lang="ts">
	import { untrack } from 'svelte';
	import { prefersReducedMotion } from 'svelte/motion';
	import { MediaQuery } from 'svelte/reactivity';
	import { browser } from '$app/env';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { findItem } from '../apply.js';
	import { conflictsOf, nextDetails, nextItem, phaseOf, untilText } from '../insights.js';
	import { itemKindName, partsOf } from '../custom.js';
	import { nameOf, type Original, type Packed, type TripView } from '../model.js';
	import { waitingStays } from '../options.js';
	import { isEmpty, outfitsOf, overviewOf, type Lead } from '../overview.js';
	import { lengthText, windowsText } from '../possible.js';
	import { formatRange, localTime, shortDay } from '../time.js';
	import { counted, someOf } from '../../ui/text.js';
	import Compare from './Compare.svelte';
	import Costs from './Costs.svelte';
	import Days from './Days.svelte';
	import DayView from './DayView.svelte';
	import { dragItems } from './drag.js';
	import Glance from './Glance.svelte';
	import Icon from './Icon.svelte';
	import Ideas from './Ideas.svelte';
	import ItemDetails from './ItemDetails.svelte';
	import Notes from './Notes.svelte';
	import Overview from './Overview.svelte';
	import Packing from './Packing.svelte';
	import Prepare from './Prepare.svelte';
	import type { Preparation } from '#lib/server/trips/preparation.js';
	import { keepCopy } from './offline.js';
	import { Planner } from './planner.svelte.js';
	import SectionView from './SectionView.svelte';
	import Sheet from './Sheet.svelte';
	import Toast from './Toast.svelte';
	import TripDetails from './TripDetails.svelte';

	type Props = { view: TripView; prep?: Preparation; /** Where the items of the packing list are kept. */ stored?: Record<string, string>; original?: Original | null; now: number; offline?: boolean; /** The app has a key for the Google map. */ map?: boolean };
	let { view: loaded, prep, stored, original = null, now: loadedAt, offline = false, map = false }: Props = $props();

	let online = $state(true);
	const planner = new Planner(untrack(() => loaded), () => offline || !online);
	$effect(() => {
		const fresh = loaded;
		untrack(() => planner.refresh(fresh));
	});
	// The copy on the device follows each saved change.
	$effect(() => {
		void [planner.stored];
		if (!offline && online) untrack(() => keepCopy());
	});
	// The page can stay open for hours, so what is next follows the clock.
	let now = $derived(loadedAt);
	$effect(() => {
		now = Date.now();
		const timer = setInterval(() => (now = Date.now()), 30_000);
		return () => clearInterval(timer);
	});

	const view = $derived(planner.view);
	const { plan } = $derived(view);
	const hasIdeas = $derived(plan.windows.length + plan.shortlist.length + plan.questions.length > 0 || plan.length !== null);
	const parts = $derived(partsOf(plan.custom).filter((p) => !p.hidden));
	const VIEWS = $derived([{ id: 'plan', label: 'Plan' }, ...parts.filter((p) => p.id !== 'ideas' || !planner.readonly || hasIdeas)]);
	const shown = $derived(VIEWS.find((v) => v.id === page.url.searchParams.get('view'))?.id ?? 'plan');

	const section = $derived(plan.custom.sections.find((s) => s.id === shown));

	const phase = $derived(phaseOf(plan, now));
	const today = $derived(localTime(now, plan.timezone).date);
	/** A price is noted on the day of the person who reads it, not of the trip. */
	const here = $derived(localTime(now, Intl.DateTimeFormat().resolvedOptions().timeZone).date);
	const next = $derived(phase.state === 'running' || phase.state === 'upcoming' ? nextItem(plan, now) : null);
	const details = $derived(next && nextDetails(next, plan, view.places));
	const conflicts = $derived(plan.days.filter((d) => d.date === today).flatMap((d) => conflictsOf(plan, d)).map((i) => nameOf(i, view.places)));

	/** What the address asks for. `page.url` does not know what `replaceState` wrote, so the way back needs the one of the browser. */
	const asked = untrack(() => (browser ? new URL(location.href) : page.url).searchParams);
	// The map links to one entry.
	const linked = untrack(() => findItem(plan, asked.get('item') ?? ''));
	let chosenDay = $state(linked?.day.id ?? asked.get('day'));
	const day = $derived(plan.days.find((d) => d.id === chosenDay) ?? plan.days.find((d) => d.date === today) ?? plan.days[0]);
	const at = $derived(day ? plan.days.indexOf(day) : -1);
	let selected = $state(linked?.item.id);
	const item = $derived(selected === undefined ? undefined : findItem(plan, selected));
	let opensForm = $state(false);
	let comparing = $state<string>();
	let editsTrip = $state(false);
	let deletes = $state(false);
	async function addDay() {
		const id = crypto.randomUUID();
		if (!(await planner.change('Day added', [{ type: 'add_day', day: { id, title: '' } }]))) openDay(id);
	}

	const overview = $derived(overviewOf(view, now, stored));
	let overviewOpen = $state(asked.has('overview'));
	let addedLast = $state.raw<Packed[]>([]);
	/** What **Prepare this trip** has, which stands in the overview. */
	const hints = $derived.by(() => {
		if (!prep || offline || phase.state === 'past') return [];
		const { missing } = outfitsOf(prep, view);
		return [prep.events.length && counted(prep.events.length, 'possible event'), missing.length && `${counted(missing.length, 'piece')} of an outfit to add`].filter((text) => text !== 0);
	});
	/** The address holds it, so the way back from a place or the map opens it again. */
	$effect(() => {
		const url = new URL(location.href);
		if (shown !== 'plan' || url.searchParams.has('overview') === overviewOpen) return;
		if (overviewOpen) url.searchParams.set('overview', '1');
		else url.searchParams.delete('overview');
		replaceState(url, page.state);
	});
	function overviewTab(id: string, kind?: string): string | null {
		if (!VIEWS.some((v) => v.id === id)) return null;
		return tabHref(id) + (kind ? `&kind=${encodeURIComponent(kind)}` : '');
	}
	/** From a night without a stay to the stays of the shortlist, which then start with this night. */
	const stays = $derived.by(() => {
		const waiting = waitingStays(plan);
		const href = waiting && day && overviewTab('ideas', waiting.kind);
		return href ? { href: `${href}&night=${encodeURIComponent(day!.id)}#shortlist`, count: waiting!.count } : null;
	});
	let planBox = $state<HTMLElement>();
	/** The day is below the overview, so the page goes there. A sheet opens where the owner is. */
	function follow(lead: Lead) {
		if (lead.item !== undefined) openItem(lead.item);
		else if (lead.day !== undefined) openDay(lead.day);
		if (lead.item !== undefined && !roomy.current) return;
		planBox?.focus({ preventScroll: true });
		planBox?.scrollIntoView({ block: 'start', behavior: prefersReducedMotion.current ? 'auto' : 'smooth' });
	}

	/** With room for a third column, the details stay beside the day. */
	const roomy = new MediaQuery('width >= 76rem', false);
	const docked = $derived(roomy.current && shown === 'plan' && item?.day.id === day?.id);

	function tabHref(id: string) {
		const url = new URL(page.url.pathname, page.url.origin);
		if (id !== 'plan') url.searchParams.set('view', id);
		else if (overviewOpen) url.searchParams.set('overview', '1');
		if (chosenDay && day) url.searchParams.set('day', day.id);
		return url.pathname + url.search;
	}

	function rememberDay(id: string) {
		const url = new URL(location.href);
		url.searchParams.delete('item');
		url.searchParams.set('day', id);
		replaceState(url, page.state);
	}
	function closeItem() {
		selected = undefined;
		if (day && page.url.searchParams.has('item')) rememberDay(day.id);
	}

	let slide = $state<'earlier' | 'later'>();
	function openDay(id: string) {
		if (id === day?.id) return;
		slide = plan.days.findIndex((d) => d.id === id) > at ? 'later' : 'earlier';
		chosenDay = id;
		rememberDay(id);
		if (item && item.day.id !== id) selected = undefined;
	}
	function openItem(id: string, edits = false, keepDay = false) {
		const target = findItem(plan, id);
		if (!target) return;
		if (shown === 'plan' && !keepDay) openDay(target.day.id);
		opensForm = edits;
		selected = id;
		comparing = undefined;
	}

	const drag = dragItems({
		enabled: () => !planner.readonly,
		day: () => day!.id,
		ondrop: (id, { day: to, before }) => {
			const target = plan.days.find((d) => d.id === to)!;
			const found = findItem(plan, id);
			if (!found) return;
			const where = to === day!.id ? '' : ` to ${target.title || (target.date ? shortDay(target.date) : `day ${plan.days.indexOf(target) + 1}`)}`;
			void planner.change(`Moved ${nameOf(found.item, view.places)}${where}`, [{ type: 'move_item', item_id: id, day_id: to, before }]);
		}
	});

	// A swipe to the side opens the next day. The strip of days and the handles keep their own gestures.
	let touch: { x: number; y: number; at: number } | undefined;
	function touchstart(event: TouchEvent) {
		const target = event.target as Element;
		const only = event.touches.length === 1 && !target.closest('[data-handle], .scroll, input, textarea, select');
		touch = only ? { x: event.touches[0]!.clientX, y: event.touches[0]!.clientY, at: event.timeStamp } : undefined;
	}
	function touchend(event: TouchEvent) {
		if (!touch) return;
		const { clientX, clientY } = event.changedTouches[0]!;
		const [x, y] = [clientX - touch.x, clientY - touch.y];
		if (Math.abs(x) < 56 || Math.abs(x) < 2 * Math.abs(y) || event.timeStamp - touch.at > 600) return;
		const other = plan.days[at + (x < 0 ? 1 : -1)];
		if (other) openDay(other.id);
	}
	function keydown(event: KeyboardEvent) {
		if (event.key !== 'z' || !(event.metaKey || event.ctrlKey) || event.shiftKey) return;
		// Inside a field, the browser undoes the typing.
		if ((event.target as Element).closest('input:not([type="radio"], [type="checkbox"]), textarea, select')) return;
		event.preventDefault();
		void planner.undo();
	}
	/** The open tab can be beside the screen when there are own sections. */
	const visible = (active: boolean) => (link: HTMLElement) => {
		const list = link.closest('ul')!;
		if (active) list.scrollLeft = Math.max(0, link.offsetLeft - list.offsetLeft - (list.clientWidth - link.clientWidth) / 2);
	};
	let zonesCache: string[] | undefined;
	const getZones = () => (zonesCache ??= typeof Intl.supportedValuesOf === 'function' ? Intl.supportedValuesOf('timeZone') : []);
</script>

<svelte:head><title>{plan.title} · Trips · Sjel</title></svelte:head>
<svelte:window bind:online onkeydown={keydown} />

<div class="trip" data-wide>
	<header>
		<div class="top">
			<div class="title">
				{#if !offline}<a class="back" href="/trips"><Icon name="left" /><span>Trips</span></a>{/if}
				<h1>{plan.title}</h1>
				<p class="meta muted">
					<span>{plan.start || !plan.windows.length ? formatRange(plan.start, plan.end) : windowsText(plan.windows)}</span>
					{#if !plan.start && plan.length}<span>{lengthText(plan.length)}</span>{/if}
					{#if phase.state !== 'undated'}<span class={{ live: phase.state === 'running' }}>{phase.text}</span>{/if}
					{#if plan.status && phase.state !== 'running'}<span class="status">{plan.status}</span>{/if}
					<span>{view.home === 'vault' ? 'Vault' : 'Sjel'}<span class="visually-hidden"> holds this trip</span></span>
				</p>
			</div>
			<div class="actions">
				{#if map && online && !offline}<a class="button icon" aria-label="Map" href="{page.url.pathname}/map{shown === 'plan' && day ? `?day=${encodeURIComponent(day.id)}` : ''}" data-sveltekit-reload><Icon name="activity" /></a>{/if}
				{#if !planner.readonly}<button type="button" class="button icon" aria-label="Edit the trip" onclick={() => { deletes = false; editsTrip = true; }}><Icon name="edit" /></button>{/if}
			</div>
		</div>
		{#if view.locked && !offline}<p class="hint muted small">{view.locked}</p>{/if}
		{#if !online && !offline}<p class="notice small" role="status">No connection. You see the trip as it was loaded, and changes are off until the connection is back.</p>{/if}
		{#if plan.sample && !planner.readonly}
			<div class="sample muted small">
				<p>A sample from public sources. Change it, keep it or delete it.</p>
				<p class="choices"><button type="button" class="button quiet" onclick={() => planner.change('Kept as your trip', [{ type: 'update_trip', changes: { sample: false } }])}>Keep</button><button type="button" class="button quiet" onclick={() => { deletes = true; editsTrip = true; }}>Delete…</button></p>
			</div>
		{:else if plan.sample}<p class="muted small">A sample from public sources.</p>{/if}
		<nav aria-label="Parts of the trip">
			<ul>
				{#each VIEWS as { id, label } (id)}
					<li><a href={tabHref(id)} {@attach visible(shown === id)} aria-current={shown === id ? 'page' : undefined} data-sveltekit-reset="false" data-sveltekit-replacestate>{label}</a></li>
				{/each}
			</ul>
		</nav>
		{#if shown === 'plan' && next && details && (phase.state === 'running' || next.start === null || next.start - now < 3 * 24 * 3600_000)}
			<div class="next">
				<button type="button" onclick={() => openItem(next.item.id, false, true)}>
					<span class="when">{next.running ? 'Now' : 'Next'}{details.time ? ` ${details.time}` : ''}</span>
					<span class="what">{nameOf(next.item, view.places)}</span>
					<span class="until">{next.running ? `Until ${details.until}` : next.start === null ? 'Today, no time set' : untilText(next.start, now)}</span>
					{#if details.route}<span class="route">{details.route}{!next.running && details.until ? ` · Arrives ${details.until}` : ''}</span>{/if}
					{#if conflicts.length}<span class="conflict"><Icon name="alert" />Times do not fit today: {someOf(conflicts)}</span>{/if}
				</button>
				{#if details.directions}
					<a href={details.directions.href} rel="noreferrer">Directions<span class="visually-hidden"> to {details.directions.name} in Google Maps</span></a>
				{/if}
			</div>
		{/if}
	</header>

	{#snippet prepare(inside: boolean)}
		{#if prep && !offline}<Prepare {planner} {prep} {shown} {inside} openDay={(id) => follow({ text: '', day: id })} bind:last={addedLast} />{/if}
	{/snippet}
	{#if shown === 'plan' && !isEmpty(overview)}
		<Overview of={overview} trip={view.id} {hints} {offline} bind:open={overviewOpen} tab={overviewTab} onlead={follow}>{@render prepare(true)}</Overview>
	{:else}
		{@render prepare(false)}
	{/if}

	{#if shown === 'plan' && day}
		<div class="plan" tabindex="-1" bind:this={planBox} {@attach drag}>
			<div class="days"><Days {view} open={day.id} {today} onopen={openDay} onadd={planner.readonly ? undefined : addDay} /></div>
			<!-- svelte-ignore a11y_no_static_element_interactions (the swipe is a shortcut for the list of days) -->
			<div class="open" ontouchstart={touchstart} ontouchend={touchend}>
				{#key day.id}
					<div class={['slide', slide]}><DayView {planner} {day} {selected} {stays} onselect={openItem} oncompare={(id) => (comparing = id)} /></div>
				{/key}
			</div>
			<aside aria-label={docked && item ? 'Details' : 'At a glance'}>
				{#if docked && item}
					<div class="docked">
						<div class="bar"><span class="muted small">{itemKindName(plan, item.item)}</span><button type="button" class="button icon" aria-label="Close the details" onclick={closeItem}><Icon name="close" /></button></div>
						{#key selected}<ItemDetails {planner} id={selected!} edits={opensForm} onclose={closeItem} oncompare={(id) => (comparing = id)} onopen={openItem} />{/key}
					</div>
				{:else}
					<Glance {planner} {day} />
				{/if}
			</aside>
		</div>
	{:else if shown === 'plan'}
		<p class="empty">This trip has no days yet.</p>
	{:else if shown === 'ideas'}
		<Ideas {planner} today={here} onopen={openItem} />
	{:else if shown === 'packing'}
		<Packing {planner} {offline} {stored} />
	{:else if shown === 'costs'}
		<Costs {planner} onselect={openItem} />
	{:else if section}
		{#key section.id}<SectionView {planner} {section} />{/key}
	{:else}
		<Notes {planner} {original} />
	{/if}

	{#if item || editsTrip}
		<datalist id="time-zones">{#each getZones() as zone (zone)}<option value={zone}></option>{/each}</datalist>
	{/if}
</div>

{#if item && !docked}
	{#key selected}
		<Sheet title={itemKindName(plan, item.item)} onclose={closeItem}>
			<ItemDetails {planner} id={selected!} edits={opensForm} onclose={closeItem} oncompare={(id) => { closeItem(); comparing = id; }} onopen={openItem} />
		</Sheet>
	{/key}
{/if}
{#if comparing !== undefined}
	<Sheet title="Compare" wide onclose={() => (comparing = undefined)}>
		<Compare {planner} id={comparing} onopen={openItem} onchosen={() => (comparing = undefined)} />
	</Sheet>
{/if}
{#if editsTrip}
	<Sheet title="Trip" onclose={() => (editsTrip = false)}><TripDetails {planner} {deletes} /></Sheet>
{/if}
<Toast {planner} />

<style>
	.trip {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	header {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.25rem;
	}
	.top {
		display: flex;
		align-items: start;
		justify-content: space-between;
		gap: 0.5rem;
	}
	.actions {
		display: flex;
		flex: none;
		margin-right: -0.5rem;
	}
	/* On the phone, the name of the trip is the bar at the top: back, name, edit. */
	.title {
		display: grid;
		flex: 1;
		grid-template-columns: auto minmax(0, 1fr);
		align-items: center;
		min-width: 0;
	}
	.back {
		display: grid;
		place-items: center;
		width: var(--target);
		height: var(--target);
		margin-left: -0.875rem;
		text-decoration: none;
	}
	.back span {
		position: absolute;
		overflow: hidden;
		width: 1px;
		height: 1px;
		clip-path: inset(50%);
	}
	.meta {
		grid-column: 1 / -1;
	}
	h1 {
		font-size: 1.375rem;
		line-height: 1.2;
		overflow-wrap: anywhere;
	}
	.meta {
		display: flex;
		flex-wrap: wrap;
		gap: 0 0.875rem;
	}
	.live {
		color: var(--accent);
		font-weight: 550;
	}
	.status::first-letter {
		text-transform: uppercase;
	}
	.hint {
		max-width: 40rem;
	}
	.sample {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0 1rem;
	}
	.sample .choices {
		display: flex;
		gap: 0.25rem;
		margin-left: -0.875rem;
		padding: 0;
	}
	nav ul {
		display: flex;
		width: fit-content;
		max-width: 100%;
		padding: 0.1875rem;
		border-radius: calc(var(--target) / 2);
		background: var(--control);
		/* Own sections can need more room than the screen has. */
		overflow-x: auto;
		overflow-y: hidden;
		scrollbar-width: none;
	}
	nav a {
		white-space: nowrap;
		display: flex;
		align-items: center;
		min-height: calc(var(--target) - 0.375rem);
		padding: 0 clamp(0.625rem, 3vw, 0.9375rem);
		border-radius: calc(var(--target) / 2 - 0.1875rem);
		color: var(--muted);
		font-size: 0.9375rem;
		font-weight: 560;
		text-decoration: none;
	}
	nav a[aria-current] {
		background: var(--chosen);
		box-shadow: 0 1px 3px rgb(9 40 43 / 0.16);
		color: var(--text);
	}
	/* The time and how long until then, the whole name, and what does not fit. */
	.next {
		display: grid;
		min-width: 0;
		margin-top: 0.75rem;
		border-radius: var(--radius);
		background: var(--card);
		box-shadow: var(--raise);
	}
	.next button {
		display: grid;
		grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
		gap: 0.25rem 0.625rem;
		padding: 0.625rem 0.875rem;
		border: none;
		border-radius: inherit;
		background: none;
		text-align: start;
		overflow-wrap: anywhere;
		cursor: pointer;
	}
	.next a {
		display: flex;
		align-items: center;
		min-height: 2.75rem;
		padding-inline: 0.875rem;
		border-top: 1px solid var(--line);
		font-weight: 600;
	}
	.route {
		grid-column: 1 / -1;
		font-size: 0.875rem;
	}
	.next button:hover {
		background: var(--fill);
	}
	.when {
		color: var(--accent);
		font-weight: 600;
		font-variant-numeric: tabular-nums;
	}
	.until {
		grid-area: 1 / 2;
		color: var(--muted);
		text-align: end;
	}
	.what,
	.conflict {
		grid-column: 1 / -1;
		overflow-wrap: anywhere;
	}
	.what {
		font-weight: 620;
	}
	.conflict {
		display: flex;
		gap: 0.375rem;
		color: var(--warn);
		font-size: 0.875rem;
		font-weight: 550;
	}
	.plan {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
		isolation: isolate;
	}
	.plan:focus {
		outline: none;
	}
	.plan:global(.dragging) {
		cursor: grabbing;
		-webkit-user-select: none;
		user-select: none;
	}
	.days {
		position: sticky;
		z-index: 3;
		top: calc(env(safe-area-inset-top) + 0.5rem);
		min-width: 0;
		border-radius: 1.5rem;
		background: var(--glass);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.35);
		backdrop-filter: blur(1.5rem) saturate(1.35);
		box-shadow: var(--raise);
	}
	.open {
		min-width: 0;
		/* The browser scrolls up and down, and a swipe to the side is for the days. */
		touch-action: pan-y pinch-zoom;
	}
	aside {
		min-width: 0;
		padding-top: 1rem;
	}
	.slide:is(.earlier, .later) {
		animation: slide 180ms cubic-bezier(0.2, 0, 0, 1);
	}
	.later {
		--from: 1.25rem;
	}
	.earlier {
		--from: -1.25rem;
	}
	@keyframes slide {
		from {
			opacity: 0;
			translate: var(--from, 0) 0;
		}
	}
	.bar {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}

	@media (width >= 56rem) {
		.trip {
			gap: 1.75rem;
		}
		header {
			grid-template-columns: minmax(0, 1fr) fit-content(40%) auto;
			gap: 1rem;
		}
		nav {
			grid-column: 1 / -1;
		}
		header > :is(p, .sample) {
			grid-column: 1 / -1;
		}
		/* The name, what comes next and the actions stand beside each other, with the actions at the right edge. */
		.top {
			display: contents;
		}
		.title {
			display: block;
			grid-area: 1 / 1;
		}
		.actions {
			grid-area: 1 / 3;
		}
		.back {
			display: inline-flex;
			align-items: center;
			width: auto;
			height: 1.75rem;
			margin-left: -0.375rem;
			font-size: 0.875rem;
		}
		.back :global(svg) {
			width: 1.125rem;
			height: 1.125rem;
		}
		.back span {
			position: static;
			width: auto;
			height: auto;
			clip-path: none;
		}
		h1 {
			font-size: 2rem;
		}
		.meta {
			padding-top: 0.25rem;
		}
		.next {
			grid-area: 1 / 2;
			align-self: end;
			margin: 0;
		}
		.plan {
			grid-template-columns: 13rem minmax(0, 1fr);
			align-items: start;
			gap: 1.75rem 1.5rem;
		}
		.days {
			top: 1.5rem;
			border-radius: 0;
			background: none;
			-webkit-backdrop-filter: none;
			backdrop-filter: none;
			box-shadow: none;
			max-height: calc(100dvh - 3rem);
			overflow-y: auto;
			padding-inline: 0.75rem;
			margin-inline: -0.75rem;
		}
		aside {
			grid-column: 2;
		}
	}
	@media (width >= 76rem) {
		.plan {
			grid-template-columns: 12rem minmax(0, 1fr) 20rem;
			gap: 1.75rem;
		}
		aside {
			grid-column: auto;
			position: sticky;
			top: 1.5rem;
			max-height: calc(100dvh - 3rem);
			margin-inline: -0.25rem;
			padding: 0 0.25rem 2rem;
			overflow-y: auto;
		}
	}
</style>
