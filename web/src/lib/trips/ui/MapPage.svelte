<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { refreshAll } from '$app/navigation';
	import { page } from '$app/state';
	import type { MapSettings } from '#lib/server/settings/map.js';
	import type { Outline, Point } from '#lib/server/trips/google.js';
	import { blankItem, blankOption, type Operation, type TripView } from '../model.js';
	import { formatDuration, shortDay } from '../time.js';
	import AddPlace, { type Added } from './AddPlace.svelte';
	import { formatDistance, loadGoogle, locateAll, travel, WAYS, type Google, type GoogleMap, type Marker, type Spot, type Travel, type Way } from './google.js';
	import Icon from './Icon.svelte';
	import { send } from './planner.svelte.js';

	let { trip, settings, known }: { trip: Outline; settings: MapSettings; known: Point[] } = $props();
	const uid = $props.id();
	const planPath = $derived(`/trips/${encodeURIComponent(trip.id)}`);

	/** A day, or the whole trip when it is empty. */
	// svelte-ignore state_referenced_locally (the address names only the first one)
	let day = $state(trip.days.find((d) => d.id === page.url.searchParams.get('day'))?.id ?? '');
	const back = $derived(day ? `${planPath}?${new URLSearchParams({ day })}` : planPath);
	let showsIdeas = $state(true);
	let selected = $state<string>();

	// This device was asked once whether Google may see the places.
	const AGREED = 'google-maps';
	let stage = $state<'start' | 'ask' | 'loading' | 'ready' | 'failed' | 'refused'>('start');
	let google = $state.raw<Google>();
	let map = $state.raw<GoogleMap>();
	let element: HTMLElement;
	let side: HTMLElement;
	let addButton = $state<HTMLElement>();
	let spots = $state.raw(new Map<string, Spot>());
	/** Place IDs that Google was asked for on this visit, so a missing one is not asked for again and again. */
	const asked = new Set<string>();
	let locating = $state(0);

	onMount(() => {
		// This page has a wider policy than the others. A full load of the next page ends it.
		document.body.setAttribute('data-sveltekit-reload', '');
		let agreed = false;
		try {
			agreed = localStorage.getItem(AGREED) === 'yes';
		} catch {
			// Without storage the page asks each time.
		}
		if (agreed) void start();
		else stage = 'ask';
		return () => document.body.removeAttribute('data-sveltekit-reload');
	});
	function agree() {
		try {
			localStorage.setItem(AGREED, 'yes');
		} catch {
			// It asks again next time.
		}
		void start();
	}
	async function start() {
		stage = 'loading';
		try {
			google = await loadGoogle(settings.browserKey, () => (stage = 'refused'));
			const [{ Map: GoogleMapClass }] = await Promise.all([google.importLibrary('maps'), google.importLibrary('marker'), google.importLibrary('core')]);
			const theme = document.documentElement.dataset.theme;
			const dark = theme ? theme === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches;
			map = new GoogleMapClass(element, {
				center: { lat: 30, lng: 20 },
				zoom: 2,
				mapId: settings.mapId,
				colorScheme: dark ? 'DARK' : 'LIGHT',
				// No Street View, which has its own price, and no places of Google with their own texts.
				disableDefaultUI: true,
				zoomControl: true,
				clickableIcons: false,
				gestureHandling: 'cooperative'
			});
			if (stage === 'loading') stage = 'ready';
		} catch {
			if (stage === 'loading') stage = 'failed';
		}
	}

	type Pin = { id: string; name: string; label: string; idea: boolean; detail: string; spot: Spot | undefined; google: string | null };
	const fromServer = $derived(new Map(known.map((p) => [p.id, { lat: p.lat, lng: p.lon }])));
	const spotOf = (s: { google: string | null; own: { lat: number; lon: number } | null }): Spot | undefined =>
		s.own ? { lat: s.own.lat, lng: s.own.lon } : s.google === null ? undefined : (spots.get(s.google) ?? fromServer.get(s.google));
	const open = $derived(trip.days.find((d) => d.id === day));
	const dayName = (i: number) => {
		const d = trip.days[i]!;
		return `${d.date ? shortDay(d.date) : `Day ${i + 1}`}${d.title ? `, ${d.title}` : ''}`;
	};
	/** The entries in the order of the plan. A day starts at the stay of the night before. */
	const entries = $derived([
		...(open ? open.stays.flatMap((id) => trip.stops.filter((s) => s.id === id)).map((s) => ({ ...s, start: true })) : []),
		...trip.stops.filter((s) => !open || s.day === open.id).map((s) => ({ ...s, start: false }))
	]);
	const stops = $derived.by(() => {
		let count = 0;
		return entries.map((s): Pin => {
			const spot = spotOf(s);
			const at = trip.days.findIndex((d) => d.id === s.day);
			const label = s.start ? '•' : !open ? String(at + 1) : spot ? String(++count) : '';
			const detail = s.start ? 'Where the day starts' : [open ? '' : dayName(at), s.time, s.kind].filter(Boolean).join(' · ');
			return { id: s.id, name: s.name, idea: false, spot, google: s.google, label, detail };
		});
	});
	const ideas = $derived(
		showsIdeas ? trip.ideas.map((s): Pin & { travels: boolean } => ({ id: s.id, name: s.name, idea: true, spot: spotOf(s), google: s.google, label: '★', detail: `Shortlist · ${s.kind}`, travels: s.travels })) : []
	);
	const pinned = $derived(stops.filter((p) => p.spot));
	const pinnedIdeas = $derived(ideas.filter((p) => p.spot));
	const missing = $derived([...stops, ...ideas.filter((p) => p.google || !p.travels)].filter((p) => !p.spot));
	const chosen = $derived([...stops, ...ideas].find((p) => p.id === selected));

	// Only the places that this view shows are asked for.
	$effect(() => {
		if (!google || stage !== 'ready') return;
		const ids = [...stops, ...ideas].flatMap((p) => (p.google && !p.spot && !asked.has(p.google) ? [p.google] : []));
		if (!ids.length) return;
		for (const id of ids) asked.add(id);
		locating++;
		void locateAll(google, ids)
			.then(keep, () => {})
			.finally(() => locating--);
	});
	function keep(found: Map<string, Spot>) {
		if (!found.size) return;
		spots = new Map([...spots, ...found]);
		const points = [...found].map(([id, { lat, lng }]) => ({ id, lat, lon: lng }));
		// Without this answer, the next visit asks Google again.
		void send('/api/trips/points', { points }).catch(() => {});
	}

	let markers = new Map<string, Marker>();
	$effect(() => {
		if (!google || !map) return;
		const pins = [...pinnedIdeas, ...pinned];
		const on = map;
		let current = true;
		void Promise.all([google.importLibrary('marker'), google.importLibrary('core')]).then(([{ AdvancedMarkerElement }, { LatLngBounds }]) => {
			if (!current) return;
			for (const marker of markers.values()) marker.map = null;
			const bounds = new LatLngBounds();
			markers = new Map(
				pins.map((pin) => {
					const content = document.createElement('span');
					content.className = pin.idea ? 'trip-pin idea' : 'trip-pin';
					content.textContent = pin.label;
					const marker = new AdvancedMarkerElement({ map: on, position: pin.spot, title: pin.name, content, gmpClickable: true });
					marker.addEventListener('gmp-click', () => select(pin.id));
					bounds.extend(pin.spot!);
					return [pin.id, marker];
				})
			);
			mark();
			if (pins.length === 1) {
				on.setCenter(pins[0]!.spot!);
				on.setZoom(14);
			} else if (pins.length) on.fitBounds(bounds, 48);
		});
		return () => (current = false);
	});
	function mark() {
		for (const [id, marker] of markers) {
			marker.querySelector('.trip-pin')?.classList.toggle('on', id === selected);
			marker.zIndex = id === selected ? 1 : null;
		}
	}
	function select(id: string, fromList = false) {
		selected = id;
		mark();
		const spot = [...stops, ...ideas].find((p) => p.id === id)?.spot;
		if (fromList && spot) map?.panTo(spot);
	}

	let way = $state<Way>('WALKING');
	let route = $state.raw<Travel & { at: string; from: string[]; way: Way }>();
	let routing = $state(false);
	let routeError = $state('');
	function dropRoute() {
		for (const line of route?.lines ?? []) line.setMap(null);
		route = undefined;
		routeError = '';
	}
	/** Another day, another order or another place has another route. */
	const order = $derived(open ? pinned.map((p) => `${p.id} ${p.spot!.lat} ${p.spot!.lng}`).join(' ') : '');
	let routed = '';
	$effect(() => {
		if (order !== routed) dropRoute();
	});
	async function showRoute() {
		dropRoute();
		routing = true;
		const from = pinned;
		const asks = order;
		const by = way;
		try {
			const answer = await travel(google!, from.map((p) => p.spot!), by);
			if (asks !== order || by !== way) return;
			routed = asks;
			for (const line of answer.lines) line.setMap(map!);
			route = { ...answer, way: by, from: from.map((p) => p.id), at: new Date().toTimeString().slice(0, 5) };
		} catch {
			routeError = 'Google gave no route. It may not know a way between two stops, or the limit for today is used up.';
		} finally {
			routing = false;
		}
	}
	const legAfter = (at: number) => route?.legs[at];
	const total = $derived(route?.legs.reduce<{ ms: number; metres: number }>((sum, l) => ({ ms: sum.ms + (l.ms ?? 0), metres: sum.metres + l.metres }), { ms: 0, metres: 0 }));

	let adds = $state.raw<{ id?: string; idea?: boolean; name: string; location: string }>();
	let notice = $state.raw<{ text: string; undo?: { revision: number; next: number } }>();
	const near = $derived((pinned[0] ?? pinnedIdeas[0])?.spot);
	const path = $derived(`/api/trips/${encodeURIComponent(trip.id)}`);
	async function change(summary: string, operations: Operation[]): Promise<string | null> {
		const { revision } = trip;
		try {
			const view = await send<TripView>(`${path}/changes`, { base_revision: revision, summary, operations });
			notice = { text: summary, undo: { revision, next: view.revision } };
			await refreshAll();
			return null;
		} catch (problem) {
			const { message, status } = problem as Error & { status?: number };
			if (status === 409) await refreshAll();
			return message;
		}
	}
	async function undo({ revision, next }: { revision: number; next: number }) {
		try {
			await send(`${path}/restore`, { base_revision: next, revision });
			notice = { text: 'Undone' };
		} catch (problem) {
			notice = { text: (problem as Error).message };
		}
		await refreshAll();
	}
	async function add({ google: google_place_id, spot, name, to, kind }: Added): Promise<string | null> {
		const entry = adds!;
		const id = entry.id ?? crypto.randomUUID();
		const operation = ((): Operation => {
			if (entry.id) return entry.idea ? { type: 'update_option', option_id: id, changes: { google_place_id } } : { type: 'update_item', item_id: id, changes: { google_place_id } };
			if (!to) return { type: 'add_option', option: blankOption(id, trip, { title: name, kind: kind === 'stay' ? 'stay' : 'activity', google_place_id }) };
			return { type: 'add_item', day_id: to, item: blankItem(id, trip, { title: name, kind, google_place_id }) };
		})();
		// Before the entry appears, so the page does not ask Google for the same place again.
		asked.add(google_place_id);
		keep(new Map([[google_place_id, spot]]));
		const problem = await change(entry.id ? `${name} is on the map` : `Added ${name}`, [operation]);
		if (problem) return problem;
		if (!entry.id && to && day) day = to;
		if (!entry.id && !to) showsIdeas = true;
		select(id);
		await close();
		return null;
	}
	/** The search takes the place of the list, so the focus goes back to where it came from, or to the new entry. */
	async function close() {
		adds = undefined;
		await tick();
		(side.querySelector<HTMLElement>('.stop[aria-pressed="true"]') ?? addButton)?.focus();
	}
	const href = (pin: Pin) => `${planPath}?${new URLSearchParams(pin.idea ? { view: 'ideas', option: pin.id } : { item: pin.id })}`;
	const locationOf = (id: string) => [...trip.stops, ...trip.ideas].find((s) => s.id === id)?.location ?? '';
</script>

<svelte:head><title>Map · {trip.title} · Trips · Sjel</title></svelte:head>

<div class="page" data-wide>
	<header>
		<a class="button icon" href={back} aria-label="Back to the trip"><Icon name="left" /></a>
		<div><h1>Map</h1><p class="muted">{trip.title}</p></div>
	</header>

	{#if stage === 'ask'}
		<section class="ask">
			<p>The map comes from Google. When you open it, Google sees your internet address, the places on it, what you search for and the routes you ask for. The app does not send it the names, notes, prices or bookings of the trip.</p>
			<p class="muted small">Google's <a href="https://maps.google.com/help/terms_maps/" rel="noreferrer">terms</a> and <a href="https://policies.google.com/privacy" rel="noreferrer">privacy policy</a> apply to it. This device asks once.</p>
			<div><button type="button" class="button primary" onclick={agree}>Show the map</button></div>
		</section>
	{:else if stage === 'failed' || stage === 'refused'}
		<section class="ask">
			<p role="alert">{stage === 'refused' ? 'Google did not accept the key of this app. It may belong to another address, miss a right or be over its limit.' : 'The map did not load. Check the connection.'}</p>
			<p class="actions"><button type="button" class="button" onclick={() => location.reload()}>Try again</button><a class="button quiet" href={back}>Back to the trip</a></p>
		</section>
	{/if}

	{#if adds && google}
		{#key adds}<AddPlace {google} {near} days={trip.days} day={day || (trip.days[0]?.id ?? '')} entry={adds.id ? adds : undefined} onadd={add} onclose={close} />{/key}
	{/if}

	<div class="body" hidden={!!adds || (stage !== 'loading' && stage !== 'ready')}>
		<div class="canvas" bind:this={element} role="region" aria-label="Map" aria-busy={stage === 'loading'}></div>
		<div class="side" bind:this={side}>
			<div class="controls">
				<div class="field">
					<label for="{uid}-day">Show</label>
					<select id="{uid}-day" class="input" bind:value={day} onchange={() => (selected = undefined)}>
						<option value="">The whole trip</option>
						{#each trip.days as d, i (d.id)}<option value={d.id}>{dayName(i)}</option>{/each}
					</select>
				</div>
				{#if trip.ideas.length}<label class="check"><input type="checkbox" bind:checked={showsIdeas} />Shortlist</label>{/if}
			</div>
			{#if notice}<p class="small" role="status">{notice.text}{#if notice.undo}&nbsp;<button type="button" class="button quiet" onclick={() => undo(notice!.undo!)}>Undo</button>{/if}</p>{/if}

			{#if chosen}
				<section class="chosen" aria-label="Selected">
					<div><p class="name">{chosen.name}</p><p class="muted small">{chosen.detail}</p></div>
					<a class="button" href={href(chosen)}>Open<span class="visually-hidden"> {chosen.name}</span></a>
				</section>
			{/if}

			{#if pinned.length || pinnedIdeas.length}
				<ol role="list">
					{#each [...pinned, ...pinnedIdeas] as pin, i (pin.id)}
						{const leg = $derived(pin.idea ? undefined : legAfter(i))}
						<li>
							<button type="button" class="stop" aria-pressed={selected === pin.id} onclick={() => select(pin.id, true)}>
								<span class={['trip-pin', { idea: pin.idea }]} aria-hidden="true">{pin.label}</span>
								<span class="text"><span class="name">{pin.name}</span><span class="muted small">{pin.detail}</span></span>
							</button>
							{#if leg}<p class="leg muted small">{leg.ms === null ? 'Time unknown' : formatDuration(leg.ms)}, {formatDistance(leg.metres)}</p>{/if}
						</li>
					{/each}
				</ol>
			{:else if stage === 'ready' && !locating}<p class="muted">No entry has a place on the map yet.</p>{/if}
			{#if !open && pinned.length}<p class="muted small">The numbers are the days.</p>{/if}

			{#if open && pinned.length > 1 && stage === 'ready'}
				<div class="route">
					<div class="field"><label for="{uid}-way">Route</label><select id="{uid}-way" class="input" bind:value={way} onchange={dropRoute}>{#each Object.entries(WAYS) as [value, label] (value)}<option {value}>{label}</option>{/each}</select></div>
					<button type="button" class="button" disabled={routing} onclick={showRoute}>{routing ? 'Asking Google…' : 'Show the route'}</button>
				</div>
				{#if route && total}
					<p class="small" role="status">{formatDuration(total.ms)}, {formatDistance(total.metres)} in total. <span class="muted">Google Maps at {route.at}, {WAYS[route.way].toLowerCase()}{route.way === 'DRIVING' ? ', without traffic' : ''}.</span></p>
					{#each route.warnings as warning (warning)}<p class="muted small">{warning}</p>{/each}
				{/if}
				{#if routeError}<p class="problem small" role="alert">{routeError}</p>{/if}
			{/if}

			{#if stage === 'ready' && !trip.locked}<div><button type="button" class="button primary" bind:this={addButton} onclick={() => { notice = undefined; adds = { name: '', location: '' }; }}>Add a place</button></div>{/if}

			{#if stage === 'ready' && missing.length && !locating}
				<details>
					<summary>Not on the map ({missing.length})</summary>
					<ul role="list">
						{#each missing as pin (pin.id)}
							<li class="missing">
								<span><span class="name">{pin.name}</span><span class="muted small">{pin.google ? 'Google did not give this place' : pin.detail}</span></span>
								{#if !trip.locked}<button type="button" class="button quiet" onclick={() => { notice = undefined; adds = { id: pin.id, idea: pin.idea, name: pin.name, location: locationOf(pin.id) }; }}>Find<span class="visually-hidden"> {pin.name}</span></button>{/if}
							</li>
						{/each}
					</ul>
				</details>
			{/if}
		</div>
	</div>
</div>

<style>
	.page {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.25rem;
	}
	header {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		margin-left: -0.75rem;
	}
	h1 {
		font-size: 1.375rem;
		line-height: 1.2;
	}
	.ask {
		display: grid;
		gap: 0.875rem;
		max-width: 36rem;
	}
	.body,
	.side {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 1rem;
	}
	.body[hidden] {
		display: none;
	}
	.canvas {
		height: 52dvh;
		min-height: 16rem;
		border-radius: var(--radius);
		background: var(--fill);
		overflow: hidden;
	}
	.controls,
	.route {
		display: flex;
		align-items: end;
		gap: 0.75rem;
	}
	.controls .field,
	.route .field {
		flex: 1;
		min-width: 0;
	}
	.check {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
	}
	.check input {
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.chosen,
	.missing {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
	}
	.chosen {
		padding: 0.75rem 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	.chosen > div,
	.missing > span {
		display: grid;
		min-width: 0;
	}
	.chosen .button {
		background: var(--surface);
	}
	.name {
		font-weight: 550;
		overflow-wrap: anywhere;
	}
	.stop {
		display: grid;
		grid-template-columns: 1.75rem minmax(0, 1fr);
		align-items: center;
		gap: 0.75rem;
		width: 100%;
		min-height: var(--target);
		padding: 0.375rem 0;
		border: 0;
		border-radius: var(--radius-small);
		background: none;
		text-align: start;
		cursor: pointer;
	}
	.text {
		display: grid;
	}
	.stop[aria-pressed='true'] .name {
		color: var(--accent);
	}
	.leg {
		padding: 0.125rem 0 0.125rem 2.5rem;
	}
	summary {
		min-height: var(--target);
		line-height: var(--target);
		cursor: pointer;
	}
	.missing {
		min-height: var(--target);
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.problem {
		color: var(--danger);
	}
	/* Google moves the pins into its own elements, so the style must reach them there. */
	:global(.trip-pin) {
		display: grid;
		place-items: center;
		min-width: 1.75rem;
		height: 1.75rem;
		border: 2px solid var(--surface);
		border-radius: 1rem;
		background: var(--accent);
		color: var(--on-accent);
		font: 650 0.8125rem/1 system-ui, sans-serif;
	}
	:global(.trip-pin.idea) {
		border-color: var(--accent);
		background: var(--surface);
		color: var(--accent);
	}
	:global(.trip-pin.on) {
		outline: 3px solid var(--accent);
		outline-offset: 1px;
	}
	@media (width >= 56rem) {
		.body {
			grid-template-columns: minmax(0, 1fr) 21rem;
			gap: 2rem;
		}
		.canvas {
			position: sticky;
			top: 1.5rem;
			height: calc(100dvh - 9rem);
		}
	}
</style>
