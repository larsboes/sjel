<script lang="ts">
	import { onMount, tick, untrack } from 'svelte';
	import { beforeNavigate, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { Links } from '#lib/explore/edits.svelte.js';
	import { located, type Point } from '#lib/explore/geo.js';
	import { focusOn, orderedStopsOf, routeOf, tripDaysOf } from '#lib/explore/map/connect.js';
	import GlanceCard, { type Glance } from '#lib/explore/map/GlanceCard.svelte';
	import Inspector from '#lib/explore/map/Inspector.svelte';
	import LayerPanel from '#lib/explore/map/LayerPanel.svelte';
	import { contentOf, drawn, layerOf, layers, usual, worldOf, yearsOf, type LayerId } from '#lib/explore/map/layers.js';
	import Notice from '#lib/explore/Notice.svelte';
	import OneMap, { type Ground, type Pointed } from '#lib/explore/map/OneMap.svelte';
	import { core } from '#lib/explore/map/overlay.js';
	import { graphHref, isPrivate, keepView, lastView, MODES, readLens, readView, writeView, type Camera, type Mode } from '#lib/explore/map/view.js';
	import { neighbours } from '#lib/explore/journey.js';
	import type { ExploreNode } from '#lib/explore/types.js';
	import { connection } from '#lib/memory/browser.svelte.js';
	import { formatClock, ZONE } from '#lib/overview-time.js';
	import { localTime } from '#lib/trips/time.js';

	let { data } = $props();
	const links = new Links(() => data.dataset);
	const dataset = $derived(links.data);
	const first = untrack(() => readView(page.url.searchParams));
	const lens = untrack(() => readLens(page.url.searchParams));

	// --- What is shown ---------------------------------------------------------------------------------
	let mode = $state<Mode>(first.mode);
	let on = $state.raw(first.on);
	let year = $state(first.year);
	let selected = $state(untrack(() => (data.dataset.nodes.some((node) => node.id === first.at) ? first.at : '')));
	/** The records on the way to this one. */
	let trail = $state.raw<string[]>([]);
	/** Several records at one spot, to choose from. */
	let several = $state.raw<string[]>([]);
	const today = localTime(Date.now(), ZONE).date;
	const world = $derived(worldOf(dataset.nodes, dataset.links, today));
	const contents = $derived(layers.map((layer) => contentOf(layer, world, year)));
	const shown = $derived(contents.filter(({ layer }) => on.has(layer.id)));
	const allMarks = $derived(drawn(shown));
	/** Trips and plans, also those without a position. */
	const tours = $derived(contents.filter(({ layer }) => layer.id === 'trips' || layer.id === 'plans'));
	/** One pin for each trip, in the middle of its places. */
	const tripAnchors = $derived.by(() => {
		const out: typeof allMarks = [];
		for (const content of tours) {
			for (const trip of content.records) {
				const own = content.layer.marks?.(trip, world) ?? [];
				if (!own.length) continue;
				const lat = own.reduce((sum, mark) => sum + mark.point.lat, 0) / own.length;
				// The mean of the angles, so a trip across the date line keeps its middle.
				const sin = own.reduce((sum, mark) => sum + Math.sin((mark.point.lon * Math.PI) / 180), 0);
				const cos = own.reduce((sum, mark) => sum + Math.cos((mark.point.lon * Math.PI) / 180), 0);
				const lon = (Math.atan2(sin, cos) * 180) / Math.PI;
				out.push({
					point: { id: trip.id, kind: 'trip', label: trip.label, detail: trip.detail, lat, lon },
					opens: trip.id,
					label: trip.label,
					layer: content.layer,
					look: content.layer.look
				});
			}
		}
		return out;
	});
	const marks = $derived(mode === 'trips' ? tripAnchors : allMarks);
	/** The places of the coming trips, then home and the other places, then the past trips from the last one on. Never a person. */
	const kept = () => {
		const at = ({ layer, records }: (typeof contents)[number]) => records.toSorted((a, b) => (b.start ?? '').localeCompare(a.start ?? '')).flatMap((trip) => layer.marks?.(trip, world) ?? []);
		const [plans, trips] = ['plans', 'trips'].map((id) => contents.filter(({ layer }) => layer.id === id).flatMap(at));
		const own = contents.filter(({ layer }) => layer.source !== 'people' && !layer.route).flatMap(({ marks: all }) => all);
		return [...plans!, ...own, ...trips!].map(({ point }) => point);
	};
	/** How a place looks in the details, also when its layer is off. */
	const faces = $derived.by(() => {
		const all = new Map(drawn(layers.map((layer) => contentOf(layer, world))).map((mark) => [mark.point.id, mark]));
		for (const mark of marks) all.set(mark.point.id, mark);
		// A trip or a film has no position of its own, but it has a layer.
		for (const { layer, records } of contents) for (const record of records) if (!all.has(record.id)) all.set(record.id, { point: record as Point, opens: record.id, label: record.label, layer, look: layer.look });
		return all;
	});
	const DEFAULT_LAYERS = usual();
	const QUICK_LAYERS: { id: LayerId; label: string }[] = [
		{ id: 'trips', label: 'Trips' },
		{ id: 'plans', label: 'Plans' },
		{ id: 'places', label: 'Places' },
		{ id: 'go', label: 'Events' },
		{ id: 'films', label: 'Films' },
		{ id: 'stays', label: 'Stays' }
	];
	const hiddenCount = $derived([...DEFAULT_LAYERS].filter((id) => !on.has(id)).length);
	const customLayers = $derived(hiddenCount > 0 || [...on].some((id) => !DEFAULT_LAYERS.has(id)));
	const activeFilter = $derived(Boolean(year) || customLayers);
	function setPreset(next: Set<LayerId>) {
		stop();
		on = new Set(next);
		if (!layers.some((one) => one.source === 'people' && on.has(one.id))) forget();
		remember();
	}
	function resetFilters() {
		stop();
		year = '';
		on = usual();
		forget();
		remember();
		void tick().then(() => everything());
	}
	let searchFocused = $state(false);
	let blurTimer: ReturnType<typeof setTimeout>;
	$effect(() => () => clearTimeout(blurTimer));
	const quickJumps = $derived(
		dataset.nodes
			.filter((node) => node.kind === 'trip' || node.kind === 'film')
			.sort((a, b) => (b.start ?? '').localeCompare(a.start ?? ''))
			.slice(0, 5)
	);
	const pair = (id: LayerId) => layerOf(id).colour[Number(dark)]!;
	function setMode(next: Mode) {
		if (next === mode) return;
		stop();
		mode = next;
		// Only the timeline shows its year, so no other mode hides records by it.
		if (next !== 'timeline') year = '';
		if (next !== 'all') panel = false;
		void tick().then(() => !selected && map?.show(core(marks.map((mark) => mark.point))));
		remember();
	}
	function togglePanel() {
		const open = !panel;
		if (open) setMode('all');
		panel = open;
	}
	const routes = $derived(
		(mode === 'trips' ? tours : shown.filter(({ layer }) => layer.route))
			.flatMap(({ layer, records }) => records.flatMap((trip) => routeOf(world, trip.id).map((line) => ({ ...line, colour: layer.colour[Number(dark)]! }))))
	);
	const record = $derived(world.byId.get(selected));
	let asked = $state(first.day);
	let copied = $state(false);
	let copyTimer: ReturnType<typeof setTimeout>;
	$effect(() => () => clearTimeout(copyTimer));
	const tripDays = $derived(record?.kind === 'trip' ? tripDaysOf(world, record.id) : []);
	/** A day that the plan no longer has shows the whole trip. */
	const day = $derived(tripDays.some((one) => one.day === asked) ? asked : '');
	const orderedStops = $derived(record?.kind === 'trip' ? orderedStopsOf(world, record.id, day) : []);
	const focus = $derived(record ? focusOn(world, selected, dataset.suggestions, day) : null);
	const years = $derived(yearsOf(world));
	function pickDay(next: string) {
		asked = next;
		remember();
		void tick().then(() => focus?.points.size && map?.show([...focus.points.values()], false));
	}
	async function copyLink() {
		try {
			// Not the address bar: it waits, and it stays as it is while people show.
			await navigator.clipboard.writeText(location.origin + location.pathname + writeView({ camera: links.people ? undefined : camera, on, at: selected, year, mode, day }));
			copied = true;
			clearTimeout(copyTimer);
			copyTimer = setTimeout(() => (copied = false), 1600);
		} catch {
			// The browser refused. The button keeps its name, so nothing claims a copy.
		}
	}
	const yearCounts = $derived.by(() => {
		const counts = new Map<string, number>();
		for (const y of years) {
			const total = layers
				.filter((layer) => layer.days)
				.reduce((sum, layer) => sum + contentOf(layer, world, y).records.length, 0);
			counts.set(y, total);
		}
		return counts;
	});
	const maxYearCount = $derived(Math.max(1, ...yearCounts.values()));
	const totalDatedCount = $derived([...yearCounts.values()].reduce((sum, n) => sum + n, 0));
	const orderedYears = $derived(['', ...years.toReversed()]);
	const yearIndex = $derived(Math.max(0, orderedYears.indexOf(year)));
	const activeYearSummary = $derived.by(() => {
		if (!year) return '';
		const parts = contents
			.filter(({ layer, records }) => layer.days && records.length && on.has(layer.id))
			.map(({ layer, records }) => `${records.length} ${layer.label.toLowerCase()}`);
		return parts.join(' · ');
	});
	function stepYear(delta: -1 | 1) {
		const idx = Math.max(0, orderedYears.indexOf(year));
		const nextIdx = (idx + delta + orderedYears.length) % orderedYears.length;
		if (mode !== 'timeline') setMode('timeline');
		setYear(orderedYears[nextIdx]!);
	}

	let map = $state<ReturnType<typeof OneMap>>();
	let ground = $state<Ground>();
	let failed = $state(false);
	let moving = $state(false);
	let camera: Camera | undefined = first.camera;
	/** Where the map opens. */
	let opening = $state.raw(first.camera);
	let dark = $state(false);
	let wide = $state(true);
	let panel = $state(false);
	/** On a phone the details start as a small card. */
	let whole = $state(false);
	let mounted = $state(false);
	let sheet = $state<HTMLElement>();
	let side = $state<HTMLElement>();
	let head = $state<HTMLElement>();
	let stage = $state<HTMLElement>();

	const linkCount = (id: string) => neighbours(dataset.links, id).length;
	const tripPicture = (node: ExploreNode): string | undefined => {
		if (node.picture) return node.picture;
		const hit = (world.links.get(node.id) ?? []).find((link) => {
			const other = world.byId.get(link.from === node.id ? link.to : link.from);
			return other?.kind === 'trip' && other.picture;
		});
		if (!hit) return undefined;
		return world.byId.get(hit.from === node.id ? hit.to : hit.from)?.picture;
	};
	const tripSummary = (node: ExploreNode): string | undefined => {
		if (node.kind !== 'trip') return undefined;
		const edges = world.links.get(node.id) ?? [];
		const stops = edges.filter((link) => link.from === node.id && link.relation === 'stop').length;
		const films = edges.filter((link) => link.to === node.id && link.relation === 'film').length;
		const dates = node.start ? (node.end && node.end !== node.start ? `${node.start} – ${node.end}` : node.start) : '';
		return [dates, stops ? `${stops} ${stops === 1 ? 'stop' : 'stops'}` : '', films ? `${films} ${films === 1 ? 'film' : 'films'}` : ''].filter(Boolean).join(' · ') || undefined;
	};
	const glanceOf = (ids: string[], total = ids.length): Glance | undefined => {
		const nodes = ids.map((id) => world.byId.get(id)).filter((node): node is ExploreNode => Boolean(node));
		if (!nodes.length) return undefined;
		const single = nodes.length === 1 && total === 1 ? nodes[0] : undefined;
		return {
			nodes,
			total,
			faces,
			links: linkCount,
			picture: single ? tripPicture(single) : undefined,
			summary: single ? tripSummary(single) : undefined
		};
	};
	const heroPicture = $derived(record ? tripPicture(record) : undefined);
	const tripCards = $derived(
		tours.flatMap(({ records }) => records).sort((a, b) => (b.start || '0').localeCompare(a.start || '0'))
	);
	let pointed = $state.raw<Pointed | null>(null);
	const hover = $derived(pointed && !moving && !(pointed.ids.length === 1 && pointed.ids[0] === selected) ? glanceOf(pointed.ids, pointed.total) : undefined);

	/** The pixels that the panels cover, so that a chosen place lands beside them. */
	function inset() {
		const edges = { top: (head?.offsetHeight ?? 0) + (mode === 'all' && !panel ? 82 : 42), right: 0, bottom: 0, left: 0 };
		if (wide) {
			if (panel && side) edges.left = side.offsetLeft + side.offsetWidth;
			if (sheet && stage) edges.right = stage.clientWidth - sheet.offsetLeft;
			edges.bottom = 72;
		} else if (stage) {
			// The bar of the phone, and the card or sheet above it.
			const up = sheet ?? stage.querySelector<HTMLElement>('.years, .day-bar, .trip-rail');
			edges.bottom = up ? stage.clientHeight - up.offsetTop : 80;
		}
		return edges;
	}

	// --- Choosing --------------------------------------------------------------------------------------
	/** `look`: whether the map moves only when the record is hidden, or always. */
	function choose(id: string, look: 'gentle' | 'fly' = 'fly', keep = false) {
		several = [];
		if (id === selected) return;
		if (id && selected) trail = [...trail.slice(-39), selected];
		if (!id) trail = [];
		selected = id;
		asked = '';
		if (!keep) whole = false;
		sheet?.scrollTo(0, 0);
		void tick().then(() => focus?.points.size && map?.show(record && located(record) && look === 'gentle' ? [record] : [...focus.points.values()], look === 'gentle'));
		remember();
	}
	function open(ids: string[]) {
		stop();
		if (ids.length > 1) {
			selected = '';
			trail = [];
			several = ids;
		} else choose(ids[0] ?? '', 'gentle');
	}
	function back() {
		const last = trail.at(-1);
		trail = trail.slice(0, -1);
		selected = last && world.byId.has(last) ? last : '';
		void tick().then(() => focus?.points.size && map?.show([...focus.points.values()], true));
		remember();
	}
	const everything = () => (choose(''), map?.show(core(marks.map((mark) => mark.point))));
	function step(by: number) {
		const ids = [...new Set(map?.inView() ?? [])];
		if (ids.length) choose(ids[(ids.indexOf(selected) + by + ids.length + (ids.includes(selected) || by > 0 ? 0 : 1)) % ids.length]!, 'gentle');
	}
	function key(event: KeyboardEvent) {
		if (event.metaKey || event.ctrlKey || event.altKey || (event.target as HTMLElement).closest('input, select, textarea, dialog')) return;
		if (event.key === 'Escape') {
			if (query) {
				query = '';
				searchFocused = false;
			} else if (several.length) several = [];
			else if (selected) choose('');
			else if (panel) panel = false;
			else return;
		} else if (event.key === '/') {
			event.preventDefault();
			field?.focus();
			return;
		} else if (event.key === 'l' || event.key === 'L') {
			togglePanel();
		} else if (event.key === 'n' || event.key === 'p') step(event.key === 'n' ? 1 : -1);
		else if ((event.key === '[' || event.key === ']') && years.length) stepYear(event.key === '[' ? -1 : 1);
		else return;
		stop();
		event.preventDefault();
	}

	// --- People: only after a tap, and gone with the page ------------------------------------------------
	async function layer(id: LayerId, show: boolean) {
		const next = new Set(on);
		if (show) next.add(id);
		else next.delete(id);
		on = next;
		if (layerOf(id).source !== 'people') return remember();
		if (show && !links.people) {
			await links.showPeople();
			if (!links.people) forget();
		} else if (!show && !layers.some((one) => one.source === 'people' && next.has(one.id))) forget();
	}
	function forget() {
		const had = isPrivate(selected);
		links.hidePeople();
		on = new Set([...on].filter((id) => layerOf(id).source !== 'people'));
		trail = trail.filter((id) => !isPrivate(id));
		several = several.filter((id) => !isPrivate(id));
		pointed = null;
		query = '';
		// The view would still show where the person lives.
		if (had) everything();
	}
	beforeNavigate(({ willUnload }) => {
		if (!willUnload) forget();
	});

	// --- The address -----------------------------------------------------------------------------------
	let timer: ReturnType<typeof setTimeout>;
	function remember() {
		clearTimeout(timer);
		timer = setTimeout(() => {
			// With people on the map, its middle can be where one of them lives.
			if (links.people || !mounted) return;
			const query = writeView({ camera, on, at: selected, year, mode, day });
			if (query !== location.search) replaceState(location.pathname + query, {});
			keepView({ camera, on, mode });
		}, 300);
	}

	// --- Search ----------------------------------------------------------------------------------------
	const SOUGHT = ['trip', 'place', 'event', 'film', 'person', 'city', 'country', 'destination'];
	let query = $state('');
	let picked = $state(0);
	let field = $state<HTMLInputElement>();
	const plain = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
	const found = $derived.by(() => {
		const words = plain(query).split(/\s+/).filter(Boolean);
		if (!words.length) return [];
		const start = plain(query.trim());
		return dataset.nodes
			.filter((node) => SOUGHT.includes(node.kind) && words.every((word) => plain(`${node.label} ${node.detail} ${node.kind}`).includes(word)))
			.sort((a, b) => Number(plain(b.label).startsWith(start)) - Number(plain(a.label).startsWith(start)) || SOUGHT.indexOf(a.kind) - SOUGHT.indexOf(b.kind) || a.label.localeCompare(b.label))
			.slice(0, 7);
	});
	function take(node: ExploreNode | undefined) {
		if (!node) return;
		query = '';
		field?.blur();
		stop();
		choose(node.id);
	}
	function searchKey(event: KeyboardEvent) {
		if (event.key === 'ArrowDown') picked = Math.min(picked + 1, found.length - 1);
		else if (event.key === 'ArrowUp') picked = Math.max(picked - 1, 0);
		else if (event.key === 'Enter') take(found[picked]);
		else if (event.key === 'Escape') {
			if (query) query = '';
			else map?.focusMap();
		} else return;
		event.preventDefault();
	}

	// --- Years and playback ----------------------------------------------------------------------------
	const STEP = 3400;
	let playing = $state(false);
	let next: ReturnType<typeof setTimeout>;
	const journeys = $derived(contents.filter(({ layer }) => layer.id === 'trips' || layer.id === 'plans').flatMap(({ records, missing }) => records.filter((trip) => !missing.includes(trip))).sort((a, b) => (a.start ?? '9').localeCompare(b.start ?? '9')));
	function stop() {
		playing = false;
		clearTimeout(next);
	}
	function play(at = 0) {
		const trip = journeys[at];
		if (!trip) return stop(), everything();
		const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
		playing = true;
		trail = [];
		choose(trip.id, reduced ? 'gentle' : 'fly');
		trail = [];
		next = setTimeout(() => play(at + 1), reduced ? STEP + 1200 : STEP);
	}
	function setYear(value: string) {
		stop();
		year = value;
		choose('');
		void tick().then(() => {
			const dated = shown.filter(({ layer }) => layer.days).flatMap(({ marks: own }) => own.map((mark) => mark.point));
			map?.show(value && dated.length ? dated : marks.map((mark) => mark.point));
		});
		remember();
	}

	onMount(() => {
		const scheme = matchMedia('(prefers-color-scheme: dark)');
		const width = matchMedia('(width >= 56rem)');
		const look = () => (dark = document.documentElement.dataset.theme ? document.documentElement.dataset.theme === 'dark' : scheme.matches);
		const size = () => (wide = width.matches);
		const theme = new MutationObserver(look);
		// The apps keep this page, and another screen of theirs can name a record. Without an answer the app loads the page with it.
		const named = (event: Event) => {
			const { detail } = event as CustomEvent<string>;
			if (!world.byId.has(detail)) return;
			event.preventDefault();
			// A page that just came back has no size yet. The second frame has one.
			requestAnimationFrame(() => requestAnimationFrame(() => (stop(), choose(detail))));
		};
		const leave = () => (document.hidden ? (forget(), stop()) : undefined);
		look();
		size();
		panel = false;
		const last = location.search ? undefined : lastView();
		if (last) {
			on = last.on;
			mode = last.mode;
			camera = opening = last.camera;
		}
		mounted = true;
		scheme.addEventListener('change', look);
		width.addEventListener('change', size);
		theme.observe(document.documentElement, { attributeFilter: ['data-theme'] });
		document.addEventListener('visibilitychange', leave);
		document.addEventListener('sjel-map-record', named);
		addEventListener('pagehide', forget);
		return () => {
			clearTimeout(timer);
			stop();
			links.hidePeople();
			scheme.removeEventListener('change', look);
			width.removeEventListener('change', size);
			theme.disconnect();
			document.removeEventListener('visibilitychange', leave);
			document.removeEventListener('sjel-map-record', named);
			removeEventListener('pagehide', forget);
		};
	});

	/** The handle of the sheet: a pull up or down, or a tap. The click after a pull is not a tap. */
	let from = 0;
	let pulled = false;
	const handle = {
		onpointerdown: (event: PointerEvent) => {
			from = event.clientY;
			pulled = false;
			(event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
		},
		onpointerup: (event: PointerEvent) => {
			const by = event.clientY - from;
			pulled = Math.abs(by) >= 24;
			if (!pulled) return;
			if (by < 0) whole = true;
			else if (whole) whole = false;
			else choose('');
		},
		onclick: () => {
			if (!pulled) whole = !whole;
			pulled = false;
		}
	};
	/** The list of the route says these links already. */
	const STOPS: ReadonlySet<'stop'> = new Set(['stop'] as const);
	const rooms = $derived(record?.use === 'home' ? dataset.nodes.filter((node) => node.kind === 'room') : []);
	const GROUND: Record<Ground, string> = { tiles: '', outlines: 'Outlines only · Natural Earth', nothing: 'No base map' };
</script>

<svelte:head><title>Map · Sjel</title></svelte:head>
<svelte:window onkeydown={key} />

{#snippet symbol(path: string)}<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={path} /></svg>{/snippet}
{#snippet details()}
	{#if heroPicture}
		<div class="hero-photo"><img src="/api/life/pictures/{heroPicture}" alt="" loading="lazy" decoding="async" draggable="false" /></div>
	{/if}
	<Inspector
		nodes={dataset.nodes} links={dataset.links} suggestions={dataset.suggestions} {selected} people={links.people} busy={links.busy} indexed={dataset.filmDate}
		trail={trail.map((id) => world.byId.get(id)?.label ?? '')} onselect={(id) => (stop(), choose(id, 'fly', true))} onback={back} onclose={() => (stop(), choose(''))} onconnect={links.connect.bind(links)}
		offered={data.offered} onact={links.act.bind(links)} told={orderedStops.length ? STOPS : undefined}
	>
		{#snippet extra()}
			{#if record && !isPrivate(record.id)}<p class="small"><button type="button" class="button quiet copy" onclick={copyLink}>{copied ? 'Copied' : 'Copy link'}</button></p>{/if}
			{#if orderedStops.length}
				<section class="itinerary" aria-label="Ordered stops">
					<h3 class="rooms">Route {day ? `· ${day}` : ''} <span class="muted number">{orderedStops.length}</span></h3>
					<ol class="stop-list" role="list">
						{#each orderedStops as stopItem (`${stopItem.order}-${stopItem.id}`)}
							<li>
								<button type="button" class={['stop-row', { unplaced: !stopItem.located }]} onclick={() => (stop(), choose(stopItem.id, 'fly', true))}>
									<span class="num number">{stopItem.order}</span>
									<span class="label">{stopItem.label}</span>
									{#if !day && stopItem.day}<span class="muted small number">{stopItem.day.slice(5)}</span>{/if}
								</button>
							</li>
						{/each}
					</ol>
				</section>
			{/if}
			{#if rooms.length}
				<h3 class="rooms">Rooms and gear</h3>
				<ul class="rooms">
					{#each rooms as room (room.id)}<li><a href="/gear?q={encodeURIComponent(room.label)}">{room.label}</a><span class="muted number">{dataset.links.filter((link) => link.to === room.id && link.relation === 'room').length}</span></li>{/each}
				</ul>
			{/if}
			{#if focus?.missing.length}
				<p class="muted small unplaced">Without a position: {focus.missing.map((one) => one.label).join(', ')}</p>
			{/if}
		{/snippet}
	</Inspector>
{/snippet}

<div class={['stage', { moving, wide }]} bind:this={stage}>
	{#if mounted && !failed}
		<OneMap
			bind:this={map} files={data.maps} {marks} {faces} {routes} {focus} {dark} {inset}
			colour={record?.kind === 'film' ? pair('films') : pair('trips')}
			camera={opening} keep={kept} start={focus?.points.size ? [...focus.points.values()] : core(marks.map((mark) => mark.point))}
			onopen={open} onpoint={(value) => (pointed = value)} onmoving={(value) => (moving = value)}
			onmove={(value) => ((camera = value), remember())} onready={(value) => (ground = value)} onfail={() => (failed = true)}
		/>
		<!-- The swipe back of the phone starts here, so the map must not take it. -->
		<div class="edge" aria-hidden="true"></div>
	{/if}
	{#if failed}<p class="failed">This browser cannot draw the map. <a href="/explore?view=list" data-sveltekit-reload>Open the list in Explore</a></p>{/if}

	<div class="head" bind:this={head}>
		<div class="find glass">
			<h1>Map</h1>
			<input
				bind:this={field} bind:value={query} oninput={() => (picked = 0)} onkeydown={searchKey}
				onfocus={() => (searchFocused = true)}
				onblur={() => {
					clearTimeout(blurTimer);
					blurTimer = setTimeout(() => (searchFocused = false), 140);
				}}
				type="search" placeholder="Find a place, trip or film" aria-label="Find on the map" autocomplete="off" role="combobox" aria-expanded={found.length > 0 || (searchFocused && !query.trim() && quickJumps.length > 0)} aria-controls="found" aria-activedescendant={found[picked] ? `found-${picked}` : undefined}
			/>
			{#if query}
				<button type="button" class="button icon clear-btn" aria-label="Clear search" onclick={() => ((query = ''), field?.focus())}>
					{@render symbol('M6 6l12 12M18 6 6 18')}
				</button>
			{/if}
			<a class="button icon" aria-label="Switch to graph view" title="Switch to graph view" href={graphHref(selected, lens)}>{@render symbol('M6 8.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM18 10a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM11 20.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM8.400 6.300l7.200.900M7 8.300l3 7.400M16.700 9.600l-4.200 6.300')}</a>
			<button class="button icon layers-btn" aria-label="Layers" title="Layers (L)" aria-expanded={panel} onclick={togglePanel}>
				{@render symbol('m12 4 8.500 4.500-8.500 4.500-8.500-4.500ZM4 12.500l8 4.250 8-4.250M4 16.250l8 4.250 8-4.250')}
				{#if hiddenCount}<span class="dot" aria-hidden="true"></span>{/if}
			</button>
		</div>
		<div class="modes glass" role="group" aria-label="Map mode">
			{#each MODES as item (item.id)}
				<button type="button" aria-pressed={mode === item.id} onclick={() => setMode(item.id)}>{item.label}</button>
			{/each}
		</div>
		<div id="found" class={['found', 'glass', { none: !query.trim() && !(searchFocused && quickJumps.length) }]} role="listbox" aria-label="Found">
			{#if query.trim()}
				{#each found as node, i (node.id)}
					{const face = $derived(faces.get(node.id))}
					<button id="found-{i}" role="option" aria-selected={i === picked} tabindex="-1" onclick={() => take(node)}>
						<span class="swatch" style:--hue={face?.layer.colour[Number(dark)] ?? 'var(--accent)'} aria-hidden="true"></span>
						<strong>{node.label}</strong>
						<small>{[node.kind, node.start ?? node.detail].filter(Boolean).join(' · ')}</small>
					</button>
				{:else}<p class="muted small">Nothing found.</p>{/each}
			{:else if searchFocused && quickJumps.length}
				<p class="eyebrow small muted">Recent trips &amp; films</p>
				{#each quickJumps as node (node.id)}
					{const face = $derived(faces.get(node.id))}
					<button role="option" aria-selected="false" tabindex="-1" onpointerdown={(e) => e.preventDefault()} onclick={() => take(node)}>
						<span class="swatch" style:--hue={face?.layer.colour[Number(dark)] ?? 'var(--accent)'} aria-hidden="true"></span>
						<strong>{node.label}</strong>
						<small>{node.start ?? node.kind}</small>
					</button>
				{/each}
			{/if}
		</div>
		{#if mounted && !panel && mode === 'all'}
			<div class="quick" role="group" aria-label="Quick layer filters">
				{#each QUICK_LAYERS as item (item.id)}
					{const meta = $derived(layerOf(item.id))}
					{const count = $derived(contents.find((c) => c.layer.id === item.id)?.records.length ?? 0)}
					<button
						type="button"
						class={['pill-chip', 'glass', { active: on.has(item.id) }]}
						style:--hue={meta.colour[Number(dark)]}
						aria-pressed={on.has(item.id)}
						onclick={() => layer(item.id, !on.has(item.id))}
					>
						<i class={{ dashed: meta.look === 'dashed' }} aria-hidden="true"></i>
						<span>{item.label}</span>
						{#if count}<span class="num number">{count}</span>{/if}
					</button>
				{/each}
				{#if activeFilter}
					<button type="button" class="pill-chip glass reset" onclick={resetFilters}>
						{year ? `${year} · Reset` : 'Reset'} ×
					</button>
				{/if}
			</div>
		{/if}
		<!-- The line above every page is under the map. A screen reader has it. -->
		{#if connection.lostAt}<p class={['lost', 'small', { under: !panel && mode === 'all' }]} aria-hidden="true">No connection · from {formatClock(connection.lostAt)}</p>{/if}
	</div>

	{#if panel && mounted}
		<div class="side glass" bind:this={side} role="region" aria-label="Layers">
			<LayerPanel {contents} {world} {on} sources={data.sources} people={links.people} busy={links.busy} {dark} {year} onlayer={layer} onpreset={setPreset} onselect={(id) => ((panel = wide), stop(), choose(id))} onclose={() => (panel = false)} />
		</div>
	{/if}

	{#snippet dayBar()}
		{#if record?.kind === 'trip' && tripDays.length > 1}
			<nav class="day-bar glass" aria-label="Filter trip by day">
				<button type="button" aria-pressed={day === ''} onclick={() => pickDay('')}>All days</button>
				{#each tripDays as item, idx (item.day)}
					<button type="button" aria-pressed={day === item.day} onclick={() => pickDay(item.day)}>
						Day {idx + 1} <span class="muted number">{item.day.slice(5)}</span>
					</button>
				{/each}
			</nav>
		{/if}
	{/snippet}

	{#if mounted && several.length}
		{const glance = $derived(glanceOf(several))}
		<div class="sheet card glass" bind:this={sheet} role="region" aria-label="Records here">
			{#if glance}<GlanceCard {glance} {dark} onopen={(id) => choose(id, 'gentle')} onclose={() => (several = [])} />{/if}
		</div>
	{:else if mounted && record}
		<aside class={['sheet', 'glass', { peek: !wide && !whole }]} bind:this={sheet} aria-label="Details">
			{#if !wide}<button class="handle" aria-label={whole ? 'Show less' : 'Show all details'} aria-expanded={whole} {...handle}></button>{/if}
			{#if wide || whole}
				{#if !wide}{@render dayBar()}{/if}
				{@render details()}
			{:else}
				{const glance = $derived(glanceOf([selected]))}
				{#if glance}<div class="card"><GlanceCard {glance} {dark} onopen={() => (whole = true)} onclose={() => (stop(), choose(''))} /></div>{/if}
				{@render dayBar()}
			{/if}
		</aside>
	{/if}

	{#if hover && pointed && wide}
		{const left = $derived(pointed.x > (stage?.clientWidth ?? 0) - 340 - (selected ? 390 : 0))}
		{const flip = $derived(pointed.y < 190 ? 'down' : pointed.y > (stage?.clientHeight ?? 800) - 190 ? 'up' : '')}
		<div class={['hover', 'card', 'glass', flip, { left }]} style:translate="{pointed.x}px {pointed.y}px" aria-hidden="true"><GlanceCard glance={hover} {dark} /></div>
	{/if}

	{#if mounted && wide}{@render dayBar()}{/if}

	{#if mounted && mode === 'trips' && !selected && !panel && !several.length && tripCards.length}
		<nav class="trip-rail" aria-label="Trips">
			{#each tripCards as card (card.id)}
				<button type="button" class="trip-pill glass" onclick={() => (stop(), choose(card.id))}>
					{#if card.picture}
						<img src="/api/life/pictures/{card.picture}?size=small" alt="" loading="lazy" decoding="async" draggable="false" />
					{:else}
						<span class="trip-dot" aria-hidden="true"></span>
					{/if}
					<span>{card.label}{#if card.start}<span class="visually-hidden">, {card.start}</span>{/if}</span>
				</button>
			{/each}
		</nav>
	{/if}

	{#if mounted && mode === 'timeline' && years.length && !(record?.kind === 'trip' && tripDays.length > 1) && !(panel && !wide) && !(!wide && (record || several.length))}
		<div class="years glass" role="region" aria-label="Time scrubber">
			<button class="button icon" aria-label={playing ? 'Stop' : 'Play the trips'} disabled={!journeys.length} onclick={() => (playing ? stop() : play())}>
				{@render symbol(playing ? 'M8.500 6v12M15.500 6v12' : 'M8.500 5.500v13L18.500 12Z')}
			</button>
			<button class="button icon step" aria-label="Previous year" onclick={() => stepYear(-1)}>
				{@render symbol('M14.500 6 8.500 12l6 6')}
			</button>
			<div class="scrub">
				<div class="list" role="group" aria-label="Year">
					{#each orderedYears as value (value)}
						{const count = $derived(value ? (yearCounts.get(value) ?? 0) : totalDatedCount)}
						<button aria-pressed={year === value} onclick={() => setYear(value)} title={value ? `${value}: ${count} dated records` : `All years: ${count} dated records`}>
							<span>{value || 'All'}</span>
							{#if value}
								<i class="bar" style:--fill={Math.max(0.18, count / maxYearCount)} aria-hidden="true"></i>
							{/if}
						</button>
					{/each}
				</div>
				{#if orderedYears.length > 2}
					<input
						class="range"
						type="range"
						aria-label="Scrub through years"
						aria-valuetext={year ? `${year}${activeYearSummary ? ` · ${activeYearSummary}` : ''}` : `All years · ${totalDatedCount} dated records`}
						min="0"
						max={orderedYears.length - 1}
						step="1"
						value={yearIndex}
						style:--slider-progress={`${(yearIndex / Math.max(1, orderedYears.length - 1)) * 100}%`}
						oninput={(e) => setYear(orderedYears[Number(e.currentTarget.value)] ?? '')}
					/>
				{/if}
			</div>
			<button class="button icon step" aria-label="Next year" onclick={() => stepYear(1)}>
				{@render symbol('M9.500 6l6 6-6 6')}
			</button>
			{#if activeYearSummary}<span class="tally small muted">{activeYearSummary}</span>{/if}
		</div>
	{/if}
	<div class="zoom glass">
		<button aria-label="Zoom in" onclick={() => map?.zoomBy(1)}>{@render symbol('M12 5.500v13M5.500 12h13')}</button>
		<button aria-label="Zoom out" onclick={() => map?.zoomBy(-1)}>{@render symbol('M5.500 12h13')}</button>
		<button aria-label="Show everything" onclick={() => (stop(), everything())}>{@render symbol('M4.500 9V4.500H9M15 4.500h4.500V9M19.500 15v4.500H15M9 19.500H4.500V15')}</button>
	</div>
	{#if ground}
		<p class="credit">
			{#if ground === 'tiles'}<a href="https://www.openstreetmap.org/copyright" rel="noreferrer" target="_blank">© OpenStreetMap</a> · Protomaps
			{:else}{GROUND[ground]}{/if}
		</p>
	{/if}
	<div class="saved"><Notice {links} /></div>
	<p class="visually-hidden" role="status">{record ? `${record.label}, ${record.kind}${focus?.points.size ? '' : ', no position'}` : ''}</p>
</div>

<style>
	.stage {
		--gap: 0.75rem;
		--foot: calc(var(--bar) + var(--gap));
		position: fixed;
		inset: 0;
		overflow: hidden;
		isolation: isolate;
	}
	/* What floats. Keep a smooth frosted surface with a bright top rim during pan/zoom (no flashing blur drop). */
	.stage :is(.find, .found, .side, .sheet, .hover, .years, .zoom) {
		position: absolute;
		border-radius: 1.5rem;
		background: light-dark(rgb(250 252 252 / 0.8), rgb(13 24 29 / 0.8));
		box-shadow:
			inset 0 1px 0 light-dark(rgb(255 255 255 / 0.72), rgb(255 255 255 / 0.1)),
			0 0 0 0.5px light-dark(rgb(15 37 41 / 0.12), rgb(230 245 247 / 0.12)),
			var(--shadow);
	}
	.stage :is(.found, .side, .sheet, .hover) {
		background: light-dark(rgb(250 253 253 / 0.9), rgb(12 22 27 / 0.9));
	}
	.stage.moving .glass {
		opacity: 0.96;
	}
	@media (prefers-contrast: more), (prefers-reduced-transparency: reduce) {
		.stage .glass {
			background: var(--surface);
		}
	}
	.edge {
		position: absolute;
		inset: 0 auto 0 0;
		width: 1.25rem;
		display: none;
	}
	@media (pointer: coarse) {
		.edge {
			display: block;
		}
	}
	.head {
		position: absolute;
		z-index: 3;
		top: calc(env(safe-area-inset-top) + var(--gap));
		left: max(var(--gap), env(safe-area-inset-left));
		right: max(var(--gap), env(safe-area-inset-right));
		height: 3.25rem;
	}
	.stage .find {
		inset: 0;
		display: flex;
		align-items: center;
		gap: 0.75rem;
		padding: 0 0.3125rem 0 1.125rem;
		border-radius: 2rem;
	}
	h1 {
		font-size: 1.125rem;
		letter-spacing: -0.02em;
	}
	.find input {
		flex: 1;
		min-width: 0;
		height: 100%;
		padding: 0 0 0 0.75rem;
		border: 0;
		border-left: 1px solid var(--line);
		background: none;
		outline: none;
		appearance: none;
		-webkit-mask: linear-gradient(#000 0 0) center / 100% 1.5rem no-repeat;
		mask: linear-gradient(#000 0 0) center / 100% 1.75rem no-repeat;
	}
	.find input:focus {
		background: none;
		box-shadow: none;
		outline: none;
	}
	.find:has(input:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 1px;
	}
	.find input::placeholder {
		color: var(--muted);
		opacity: 1;
	}
	.find input::-webkit-search-cancel-button {
		display: none;
	}
	.find .button {
		position: relative;
		width: 2.5rem;
		min-height: 2.5rem;
		color: var(--text);
	}
	.find .clear-btn {
		width: 2rem;
		min-height: 2rem;
		color: var(--muted);
	}
	.layers-btn .dot {
		position: absolute;
		top: 0.45rem;
		right: 0.45rem;
		width: 0.45rem;
		height: 0.45rem;
		border-radius: 50%;
		background: var(--accent);
	}
	.find [aria-expanded='true'] {
		background: var(--control);
		color: var(--accent);
	}
	.stage .found {
		z-index: 4;
		inset: calc(100% + 0.5rem) 0 auto;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		padding: 0.375rem;
		border-radius: 1.25rem;
		background: light-dark(rgb(250 253 253 / 0.94), rgb(12 22 27 / 0.94));
	}
	.stage .found.none {
		display: none;
	}
	.found .eyebrow {
		padding: 0.375rem 0.75rem 0.125rem;
		font-weight: 600;
		letter-spacing: 0.02em;
	}
	.found button {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-height: 2.625rem;
		padding: 0.5rem 0.75rem;
		border: 0;
		border-radius: 0.95rem;
		background: none;
		text-align: left;
		cursor: pointer;
	}
	.found .swatch {
		flex: none;
		width: 0.625rem;
		height: 0.625rem;
		border-radius: 50%;
		background: var(--hue);
	}
	.found :is([aria-selected='true'], button:hover) {
		background: var(--fill);
	}
	.found strong {
		flex: 1;
		min-width: 0;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		font-weight: 590;
	}
	.found small {
		flex: none;
		max-width: 44%;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		color: var(--muted);
	}
	.quick {
		position: absolute;
		top: calc(100% + 3.1rem);
		left: 0;
		right: 0;
		display: flex;
		gap: 0.375rem;
		overflow-x: auto;
		scrollbar-width: none;
		padding: 0.125rem 0;
	}
	.pill-chip {
		flex: none;
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
		min-height: 2rem;
		padding: 0.25rem 0.7rem;
		border: 0;
		border-radius: 2rem;
		background: light-dark(rgb(250 252 252 / 0.76), rgb(13 24 29 / 0.74));
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 550;
		white-space: nowrap;
		box-shadow:
			inset 0 1px 0 light-dark(rgb(255 255 255 / 0.65), rgb(255 255 255 / 0.08)),
			0 0 0 0.5px light-dark(rgb(15 37 41 / 0.12), rgb(230 245 247 / 0.12)),
			0 4px 12px rgb(0 0 0 / 0.08);
		cursor: pointer;
		transition:
			background-color var(--quick),
			color var(--quick);
	}
	.pill-chip i {
		width: 0.5rem;
		height: 0.5rem;
		border-radius: 50%;
		border: 1.5px solid var(--hue);
		background: transparent;
	}
	.pill-chip i.dashed {
		border-style: dashed;
	}
	.pill-chip.active {
		background: light-dark(rgb(255 255 255 / 0.92), rgb(22 39 46 / 0.92));
		color: var(--text);
	}
	.pill-chip.active i:not(.dashed) {
		background: var(--hue);
	}
	.pill-chip .num {
		color: var(--muted);
		font-size: 0.75rem;
	}
	.pill-chip.reset {
		color: var(--accent);
		font-weight: 600;
	}
	.pill-chip:focus-visible {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	.found p {
		padding: 0.625rem 0.75rem;
	}
	.stage .side {
		z-index: 2;
		left: max(var(--gap), env(safe-area-inset-left));
		right: max(var(--gap), env(safe-area-inset-right));
		bottom: var(--foot);
		display: flex;
		flex-direction: column;
		max-height: min(66dvh, 40rem);
		overflow: hidden;
		animation: rise 260ms cubic-bezier(0.2, 0.8, 0.2, 1);
	}
	.stage .sheet {
		z-index: 2;
		left: max(var(--gap), env(safe-area-inset-left));
		right: max(var(--gap), env(safe-area-inset-right));
		bottom: var(--foot);
		max-height: min(64dvh, 40rem);
		padding: 0.25rem 1.125rem 1.125rem;
		overflow-y: auto;
		overscroll-behavior: contain;
		scrollbar-width: thin;
		animation: rise 260ms cubic-bezier(0.2, 0.8, 0.2, 1);
	}
	.stage .sheet.peek {
		padding: 0 0.75rem 0.75rem 1rem;
		overflow: hidden;
	}
	.peek .handle {
		margin: 0;
	}
	.stage .sheet.card {
		padding: 0.75rem 0.75rem 0.75rem 1rem;
	}
	.card {
		display: flex;
		align-items: center;
		gap: 0.75rem;
	}
	.card:has(:global(.many)) {
		align-items: start;
	}
	.handle {
		display: block;
		position: sticky;
		z-index: 1;
		top: 0;
		width: 100%;
		height: 1.5rem;
		margin-bottom: -0.625rem;
		padding: 0;
		border: 0;
		background: none;
		touch-action: none;
		cursor: grab;
	}
	.handle::after {
		content: '';
		display: block;
		width: 2.25rem;
		height: 0.3125rem;
		margin: 0 auto 0.375rem;
		border-radius: 1rem;
		background: var(--fill-strong);
	}
	@keyframes rise {
		from {
			opacity: 0;
			translate: 0 1rem;
		}
	}
	.stage .hover {
		z-index: 2;
		top: 0;
		left: 0;
		width: max-content;
		max-width: 17.5rem;
		padding: 0.6rem 0.85rem 0.6rem 0.7rem;
		border-radius: 1.25rem;
		transform: translate(1.25rem, -50%);
		pointer-events: none;
		animation: appear 140ms 60ms backwards;
	}
	.stage .hover:has(:global(.cover)) {
		width: 17.5rem;
		padding: 0.45rem 0.65rem 0.65rem;
	}
	.stage .hover.left {
		transform: translate(calc(-100% - 1.25rem), -50%);
	}
	.stage .hover.down {
		transform: translate(1.25rem, 0.75rem);
	}
	.stage .hover.left.down {
		transform: translate(calc(-100% - 1.25rem), 0.75rem);
	}
	.stage .hover.up {
		transform: translate(1.25rem, calc(-100% - 0.75rem));
	}
	.stage .hover.left.up {
		transform: translate(calc(-100% - 1.25rem), calc(-100% - 0.75rem));
	}
	.hero-photo {
		position: relative;
		width: calc(100% + 2.5rem);
		margin: -0.75rem -1.25rem 0.625rem;
		aspect-ratio: 16 / 9;
		overflow: hidden;
		background: var(--fill);
	}
	.hero-photo img {
		display: block;
		width: 100%;
		height: 100%;
		object-fit: cover;
	}
	.lost {
		position: absolute;
		top: calc(100% + 3.1rem);
		margin: 0;
		padding: 0.375rem 0.875rem;
		border-radius: 2rem;
		background: var(--warn-soft);
		color: var(--warn);
		font-weight: 550;
		white-space: nowrap;
	}
	/* The quick chips come first. */
	.lost.under {
		top: calc(100% + 5.6rem);
	}
	.copy {
		margin-left: -0.75rem;
	}
	.itinerary {
		display: grid;
		gap: 0.35rem;
		margin-top: 0.65rem;
	}
	.stop-list {
		display: grid;
		gap: 0.25rem;
	}
	.stop-row {
		width: 100%;
		display: flex;
		align-items: center;
		gap: 0.55rem;
		min-height: 2.25rem;
		padding: 0.35rem 0.55rem;
		border: 0;
		border-radius: 0.65rem;
		background: var(--fill);
		color: var(--text);
		text-align: left;
		cursor: pointer;
	}
	.stop-row:hover {
		background: var(--fill-strong);
	}
	.stop-row.unplaced {
		opacity: 0.68;
	}
	.stop-row .num {
		flex: none;
		display: grid;
		place-items: center;
		width: 1.35rem;
		height: 1.35rem;
		border-radius: 50%;
		background: color-mix(in oklab, var(--accent) 20%, transparent);
		color: var(--accent);
		font-size: 0.72rem;
		font-weight: 700;
	}
	.stop-row .label {
		flex: 1;
		min-width: 0;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		font-size: 0.875rem;
		font-weight: 540;
	}
	.day-bar {
		position: absolute;
		z-index: 2;
		left: max(var(--gap), env(safe-area-inset-left));
		right: calc(max(var(--gap), env(safe-area-inset-right)) + 3.75rem);
		bottom: var(--foot);
		display: flex;
		gap: 0.25rem;
		overflow-x: auto;
		overscroll-behavior-x: contain;
		scrollbar-width: none;
		padding: 0.25rem;
		border-radius: 2rem;
		background: light-dark(rgb(250 252 252 / 0.86), rgb(13 24 29 / 0.86));
		box-shadow:
			inset 0 1px 0 light-dark(rgb(255 255 255 / 0.7), rgb(255 255 255 / 0.08)),
			0 0 0 0.5px light-dark(rgb(15 37 41 / 0.12), rgb(230 245 247 / 0.12)),
			0 4px 14px rgb(0 0 0 / 0.12);
	}
	/* On a phone it is a part of the sheet, which would cover it. */
	.sheet .day-bar {
		position: static;
		flex: none;
		margin: 0 0.5rem 0.5rem;
		padding: 0;
		background: none;
		box-shadow: none;
	}
	.day-bar button {
		flex: none;
		display: inline-flex;
		align-items: center;
		gap: 0.3rem;
		min-height: 2.125rem;
		padding: 0 0.7rem;
		border: 0;
		border-radius: 2rem;
		background: none;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 560;
		white-space: nowrap;
		cursor: pointer;
	}
	.day-bar button[aria-pressed='true'] {
		background: var(--glass-chosen);
		color: var(--text);
		box-shadow: var(--shine);
	}
	.trip-rail {
		position: absolute;
		z-index: 2;
		left: max(var(--gap), env(safe-area-inset-left));
		right: calc(max(var(--gap), env(safe-area-inset-right)) + 3.75rem);
		bottom: var(--foot);
		display: flex;
		gap: 0.45rem;
		overflow-x: auto;
		overscroll-behavior-x: contain;
		scrollbar-width: none;
		padding: 0.125rem 0;
	}
	.trip-pill {
		flex: none;
		display: inline-flex;
		align-items: center;
		gap: 0.5rem;
		min-height: 2.5rem;
		padding: 0.25rem 0.8rem 0.25rem 0.25rem;
		border: 0;
		border-radius: 2rem;
		background: light-dark(rgb(250 252 252 / 0.84), rgb(13 24 29 / 0.82));
		color: var(--text);
		font-size: 0.85rem;
		font-weight: 580;
		white-space: nowrap;
		box-shadow:
			inset 0 1px 0 light-dark(rgb(255 255 255 / 0.7), rgb(255 255 255 / 0.08)),
			0 0 0 0.5px light-dark(rgb(15 37 41 / 0.12), rgb(230 245 247 / 0.12)),
			0 4px 14px rgb(0 0 0 / 0.12);
		cursor: pointer;
	}
	.trip-pill:hover {
		background: light-dark(rgb(255 255 255 / 0.94), rgb(22 39 46 / 0.94));
	}
	.trip-pill img {
		width: 2rem;
		height: 2rem;
		border-radius: 50%;
		object-fit: cover;
	}
	.trip-dot {
		width: 0.625rem;
		height: 0.625rem;
		margin-left: 0.5rem;
		border-radius: 50%;
		background: var(--accent);
	}
	.modes {
		position: absolute;
		top: calc(100% + 0.5rem);
		left: 0;
		display: inline-flex;
		padding: 0.2rem;
		border-radius: 2rem;
		background: light-dark(rgb(250 252 252 / 0.8), rgb(13 24 29 / 0.8));
		box-shadow:
			inset 0 1px 0 light-dark(rgb(255 255 255 / 0.68), rgb(255 255 255 / 0.08)),
			0 0 0 0.5px light-dark(rgb(15 37 41 / 0.12), rgb(230 245 247 / 0.12)),
			0 4px 14px rgb(0 0 0 / 0.1);
	}
	.modes button {
		min-height: 2rem;
		padding: 0 0.75rem;
		border: 0;
		border-radius: 2rem;
		background: none;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 560;
		cursor: pointer;
	}
	.modes button[aria-pressed='true'] {
		background: var(--glass-chosen);
		color: var(--text);
		box-shadow: var(--shine);
	}
	@keyframes appear {
		from {
			opacity: 0;
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.stage :is(.side, .sheet, .hover) {
			animation-name: appear;
		}
	}
	.stage .years {
		z-index: 1;
		left: max(var(--gap), env(safe-area-inset-left));
		bottom: var(--foot);
		display: flex;
		align-items: center;
		max-width: calc(100% - 2 * var(--gap) - 3.75rem);
		padding: 0.25rem;
		border-radius: 2rem;
	}
	.years > .button {
		flex: none;
		width: 2.75rem;
		min-height: 2.75rem;
		color: var(--accent);
	}
	.years .scrub {
		display: grid;
		min-width: 0;
		gap: 0.125rem;
	}
	/* Cross-browser styled range slider following modern-web-guidance/forms/slider.md. */
	.years .range {
		--slider-track-size: 0.25rem;
		--slider-thumb-size: 0.85rem;
		--slider-track-color: var(--fill-strong);
		--slider-fill-color: var(--accent);
		appearance: none;
		inline-size: calc(100% - 1rem);
		block-size: 1.125rem;
		margin: -0.25rem auto 0.0625rem;
		padding: 0;
		border: 0;
		background: transparent;
		cursor: pointer;
	}
	.years .range::-webkit-slider-runnable-track {
		block-size: var(--slider-track-size);
		border-radius: 999px;
		background: linear-gradient(
			to right,
			var(--slider-fill-color) var(--slider-progress, 0%),
			var(--slider-track-color) var(--slider-progress, 0%)
		);
	}
	.years .range::-webkit-slider-thumb {
		-webkit-appearance: none;
		appearance: none;
		inline-size: var(--slider-thumb-size);
		block-size: var(--slider-thumb-size);
		margin-block-start: calc((var(--slider-track-size) - var(--slider-thumb-size)) / 2);
		border: 0;
		border-radius: 50%;
		background: var(--slider-fill-color);
		box-shadow: 0 1px 3px rgba(0, 0, 0, 0.25);
	}
	.years .range::-moz-range-track {
		block-size: var(--slider-track-size);
		border-radius: 999px;
		background: var(--slider-track-color);
	}
	.years .range::-moz-range-progress {
		block-size: var(--slider-track-size);
		border-radius: 999px;
		background: var(--slider-fill-color);
	}
	.years .range::-moz-range-thumb {
		inline-size: var(--slider-thumb-size);
		block-size: var(--slider-thumb-size);
		border: 0;
		border-radius: 50%;
		background: var(--slider-fill-color);
	}
	.years .range:focus-visible {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
		border-radius: 0.5rem;
	}
	.years .list {
		display: flex;
		min-width: 0;
		overflow-x: auto;
		overscroll-behavior: contain;
		scrollbar-width: none;
		border-radius: 2rem;
	}
	.years .list button {
		position: relative;
		flex: none;
		display: grid;
		justify-items: center;
		align-content: center;
		gap: 0.125rem;
		min-width: 2.75rem;
		min-height: 2.75rem;
		padding: 0 0.75rem;
		border: 0;
		border-radius: 2rem;
		background: none;
		color: var(--muted);
		font-size: 0.9375rem;
		font-weight: 560;
		font-variant-numeric: tabular-nums;
		cursor: pointer;
	}
	.years .bar {
		width: calc(var(--fill, 0.2) * 100%);
		min-width: 0.45rem;
		height: 2px;
		border-radius: 1px;
		background: currentColor;
		opacity: 0.45;
	}
	.years [aria-pressed='true'] .bar {
		background: var(--accent);
		opacity: 1;
	}
	.years .step {
		width: 2rem;
		min-width: 2rem;
		color: var(--muted);
	}
	.years .tally {
		display: none;
		padding: 0 0.625rem 0 0.25rem;
		white-space: nowrap;
	}
	@media (width >= 68rem) {
		.years .tally {
			display: inline;
		}
	}
	.years .list button:focus-visible {
		outline-offset: -3px;
	}
	.years [aria-pressed='true'] {
		background: var(--glass-chosen);
		color: var(--text);
		box-shadow: var(--shine);
	}
	.stage .zoom {
		z-index: 1;
		right: max(var(--gap), env(safe-area-inset-right));
		bottom: var(--foot);
		display: grid;
		padding: 0.25rem;
		border-radius: 2rem;
	}
	.zoom button {
		display: grid;
		place-items: center;
		width: 2.75rem;
		height: 2.75rem;
		padding: 0;
		border: 0;
		border-radius: 50%;
		background: none;
		cursor: pointer;
	}
	.zoom button:hover {
		background: var(--fill);
	}
	/* Fingers zoom by themselves. */
	.stage:not(.wide) .zoom button:not(:last-child) {
		display: none;
	}
	.stage:not(.wide):has(.sheet, .side) .zoom {
		display: none;
	}
	.credit {
		position: absolute;
		z-index: 1;
		top: calc(env(safe-area-inset-top) + 4.375rem);
		right: calc(var(--gap) + 0.5rem);
		color: light-dark(#4b6265, #92acaf);
		font-size: 0.6875rem;
		text-shadow: 0 0 4px var(--bg);
	}
	.credit a {
		color: inherit;
		text-decoration: none;
	}
	.saved {
		position: absolute;
		z-index: 4;
		/* Below the search, so that it covers neither the details nor their buttons. */
		inset: calc(env(safe-area-inset-top) + var(--gap) + 3.75rem) var(--gap) auto;
		pointer-events: none;
	}
	.failed {
		display: grid;
		place-content: center;
		height: 100%;
		text-align: center;
	}
	h3.rooms {
		padding-top: 1rem;
		border-top: 1px solid var(--line);
		font-size: 0.95rem;
	}
	ul.rooms li {
		display: flex;
		align-items: center;
		justify-content: space-between;
		min-height: 2.75rem;
	}
	.unplaced {
		margin-top: 0.75rem;
	}
	@media (width >= 56rem) {
		.stage {
			--gap: 1rem;
			left: 15.75rem;
		}
		:global(.screen) .stage {
			left: 0;
		}
		.head {
			right: auto;
			width: 24.5rem;
		}
		.quick {
			right: auto;
			width: max-content;
			max-width: calc(100vw - 18rem - 2 * var(--gap));
		}
		.stage .side {
			right: auto;
			width: 21rem;
			top: calc(env(safe-area-inset-top) + var(--gap) + 6.5rem);
			bottom: auto;
			max-height: calc(100% - 6.5rem - 2 * var(--gap));
			animation-name: appear;
		}
		.stage .sheet,
		.stage .sheet.card {
			top: calc(env(safe-area-inset-top) + var(--gap));
			left: auto;
			bottom: auto;
			width: 23.5rem;
			max-height: calc(100% - 2 * var(--gap));
			padding: 0.75rem 1.25rem 1.25rem;
			animation-name: slide;
		}
		@keyframes slide {
			from {
				opacity: 0;
				translate: 1rem 0;
			}
		}
		.saved {
			right: auto;
			width: 20.5rem;
		}
		.stage .years {
			left: 50%;
			max-width: 34rem;
			translate: -50%;
		}
		.years > .button,
		.years .list button {
			min-width: 2.5rem;
			min-height: 2.5rem;
		}
		/* Beside the details, the zoom and the credit. */
		.stage:has(.sheet) .head {
			max-width: calc(100% - 23.5rem - 3 * var(--gap));
		}
		.stage:has(.sheet) .quick {
			max-width: calc(100vw - 15.75rem - 23.5rem - 3 * var(--gap));
		}
		:global(.screen) .stage:has(.sheet) .quick {
			max-width: calc(100vw - 23.5rem - 3 * var(--gap));
		}
		.stage > .day-bar {
			right: auto;
			max-width: calc(100% - 23.5rem - 3.75rem - 4 * var(--gap));
			margin-bottom: 1rem;
		}
		.stage:has(.sheet) .zoom {
			right: calc(23.5rem + 2 * var(--gap));
		}
		.stage:has(.sheet) .years {
			left: calc(50% - 11.75rem);
		}
		/* Between both panels there is only their gap. */
		.stage:has(.side):has(.sheet) .years {
			left: calc(20.5rem + 2 * var(--gap));
			max-width: calc(100% - 44rem - 5 * var(--gap) - 3.25rem);
			translate: none;
		}
		.credit {
			top: auto;
			right: calc(var(--gap) + 3.75rem);
			bottom: 0.375rem;
		}
		.stage:has(.sheet) .credit {
			right: calc(23.5rem + 2 * var(--gap) + 3.75rem);
		}
	}
	/* Here the map has room between the search and the details. */
	@media (width >= 76rem) {
		.saved {
			top: calc(env(safe-area-inset-top) + var(--gap));
			left: calc(20.5rem + 2 * var(--gap));
			right: var(--gap);
			width: auto;
		}
		.stage:has(.sheet) .saved {
			right: calc(23.5rem + 2 * var(--gap));
		}
	}
</style>
