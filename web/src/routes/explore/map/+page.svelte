<script lang="ts">
	import { onMount, tick, untrack } from 'svelte';
	import { beforeNavigate, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import { Links } from '#lib/explore/edits.svelte.js';
	import { located, type Point } from '#lib/explore/geo.js';
	import { focusOn, routeOf } from '#lib/explore/map/connect.js';
	import GlanceCard, { type Glance } from '#lib/explore/map/GlanceCard.svelte';
	import Inspector from '#lib/explore/map/Inspector.svelte';
	import LayerPanel from '#lib/explore/map/LayerPanel.svelte';
	import { contentOf, drawn, layerOf, layers, worldOf, yearsOf, type LayerId } from '#lib/explore/map/layers.js';
	import Notice from '#lib/explore/Notice.svelte';
	import OneMap, { type Ground, type Pointed } from '#lib/explore/map/OneMap.svelte';
	import { core } from '#lib/explore/map/overlay.js';
	import { graphHref, isPrivate, keepView, lastView, readLens, readView, writeView, type Camera } from '#lib/explore/map/view.js';
	import { neighbours } from '#lib/explore/journey.js';
	import type { ExploreNode } from '#lib/explore/types.js';
	import { ZONE } from '#lib/overview-time.js';
	import { localTime } from '#lib/trips/time.js';

	let { data } = $props();
	const links = new Links(() => data.dataset);
	const dataset = $derived(links.data);
	const first = untrack(() => readView(page.url.searchParams));
	const lens = untrack(() => readLens(page.url.searchParams));

	// --- What is shown ---------------------------------------------------------------------------------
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
	const marks = $derived(drawn(shown));
	/** How a place looks in the details, also when its layer is off. */
	const faces = $derived.by(() => {
		const all = new Map(drawn(layers.map((layer) => contentOf(layer, world))).map((mark) => [mark.point.id, mark]));
		for (const mark of marks) all.set(mark.point.id, mark);
		// A trip or a film has no position of its own, but it has a layer.
		for (const { layer, records } of contents) for (const record of records) if (!all.has(record.id)) all.set(record.id, { point: record as Point, opens: record.id, label: record.label, layer, look: layer.look });
		return all;
	});
	const pair = (id: LayerId) => layerOf(id).colour[Number(dark)]!;
	const routes = $derived(shown.filter(({ layer }) => layer.route).flatMap(({ layer, records }) => records.flatMap((trip) => routeOf(world, trip.id).map((line) => ({ ...line, colour: layer.colour[Number(dark)]! })))));
	const record = $derived(world.byId.get(selected));
	const focus = $derived(record ? focusOn(world, selected, dataset.suggestions) : null);
	const years = $derived(yearsOf(world));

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
	const glanceOf = (ids: string[], total = ids.length): Glance | undefined => {
		const nodes = ids.map((id) => world.byId.get(id)).filter((node): node is ExploreNode => Boolean(node));
		return nodes.length ? { nodes, total, faces, links: linkCount } : undefined;
	};
	let pointed = $state.raw<Pointed | null>(null);
	const hover = $derived(pointed && !moving && !(pointed.ids.length === 1 && pointed.ids[0] === selected) ? glanceOf(pointed.ids, pointed.total) : undefined);

	/** The pixels that the panels cover, so that a chosen place lands beside them. */
	function inset() {
		const edges = { top: head?.offsetHeight ?? 0, right: 0, bottom: 0, left: 0 };
		if (wide) {
			if (panel && side) edges.left = side.offsetLeft + side.offsetWidth;
			if (sheet && stage) edges.right = stage.clientWidth - sheet.offsetLeft;
			edges.bottom = 72;
		} else if (stage) {
			// The bar of the phone, and the card or sheet above it.
			const up = sheet ?? stage.querySelector<HTMLElement>('.years');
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
			if (several.length) several = [];
			else if (selected) choose('');
			else if (panel && !wide) panel = false;
			else return;
		} else if (event.key === 'n' || event.key === 'p') step(event.key === 'n' ? 1 : -1);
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
			const query = writeView({ camera, on, at: selected, year });
			if (query !== location.search) replaceState(location.pathname + query, {});
			keepView({ camera, on });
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
		playing = true;
		trail = [];
		choose(trip.id);
		trail = [];
		next = setTimeout(() => play(at + 1), STEP);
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
		panel = wide;
		const last = location.search ? undefined : lastView();
		if (last) {
			on = last.on;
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
	const rooms = $derived(record?.use === 'home' ? dataset.nodes.filter((node) => node.kind === 'room') : []);
	const GROUND: Record<Ground, string> = { tiles: '', outlines: 'Outlines only · Natural Earth', nothing: 'No base map' };
</script>

<svelte:head><title>Map · Sjel</title></svelte:head>
<svelte:window onkeydown={key} />

{#snippet symbol(path: string)}<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={path} /></svg>{/snippet}
{#snippet details()}
	<Inspector
		nodes={dataset.nodes} links={dataset.links} suggestions={dataset.suggestions} {selected} people={links.people} busy={links.busy} indexed={dataset.filmDate}
		trail={trail.map((id) => world.byId.get(id)?.label ?? '')} onselect={(id) => (stop(), choose(id, 'fly', true))} onback={back} onclose={() => (stop(), choose(''))} onconnect={links.connect.bind(links)}
		offered={data.offered} onact={links.act.bind(links)}
	>
		{#snippet extra()}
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
			camera={opening} start={focus?.points.size ? [...focus.points.values()] : core(marks.map((mark) => mark.point))}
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
				type="search" placeholder="Find a place, trip or film" aria-label="Find on the map" autocomplete="off" role="combobox" aria-expanded={found.length > 0} aria-controls="found" aria-activedescendant={found[picked] ? `found-${picked}` : undefined}
			/>
			<a class="button icon" aria-label="Switch to graph view" title="Switch to graph view" href={graphHref(selected, lens)}>{@render symbol('M6 8.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM18 10a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM11 20.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM8.400 6.300l7.200.900M7 8.300l3 7.400M16.700 9.600l-4.200 6.300')}</a>
			<button class="button icon" aria-label="Layers" aria-expanded={panel} onclick={() => (panel = !panel)}>{@render symbol('m12 4 8.500 4.500-8.500 4.500-8.500-4.500ZM4 12.500l8 4.250 8-4.250M4 16.250l8 4.250 8-4.250')}</button>
		</div>
		<div id="found" class={['found', 'glass', { none: !query.trim() }]} role="listbox" aria-label="Found">
			{#each found as node, i (node.id)}
				<button id="found-{i}" role="option" aria-selected={i === picked} tabindex="-1" onclick={() => take(node)}>
					<strong>{node.label}</strong><small>{[node.kind, node.start ?? node.detail].filter(Boolean).join(' · ')}</small>
				</button>
			{:else}<p class="muted small">Nothing found.</p>{/each}
		</div>
	</div>

	{#if panel && mounted}
		<div class="side glass" bind:this={side} role="region" aria-label="Layers">
			<LayerPanel {contents} {world} {on} sources={data.sources} people={links.people} busy={links.busy} {dark} {year} onlayer={layer} onselect={(id) => ((panel = wide), stop(), choose(id))} onclose={() => (panel = false)} />
		</div>
	{/if}

	{#if mounted && several.length}
		{const glance = $derived(glanceOf(several))}
		<div class="sheet card glass" bind:this={sheet} role="region" aria-label="Records here">
			{#if glance}<GlanceCard {glance} {dark} onopen={(id) => choose(id, 'gentle')} onclose={() => (several = [])} />{/if}
		</div>
	{:else if mounted && record}
		<aside class={['sheet', 'glass', { peek: !wide && !whole }]} bind:this={sheet} aria-label="Details">
			{#if !wide}<button class="handle" aria-label={whole ? 'Show less' : 'Show all details'} aria-expanded={whole} {...handle}></button>{/if}
			{#if wide || whole}{@render details()}
			{:else}
				{const glance = $derived(glanceOf([selected]))}
				{#if glance}<div class="card"><GlanceCard {glance} {dark} onopen={() => (whole = true)} onclose={() => (stop(), choose(''))} /></div>{/if}
			{/if}
		</aside>
	{/if}

	{#if hover && pointed && wide}
		{const left = $derived(pointed.x > (stage?.clientWidth ?? 0) - 340 - (selected ? 390 : 0))}
		<div class={['hover', 'card', 'glass', { left }]} style:translate="{pointed.x}px {pointed.y}px" aria-hidden="true"><GlanceCard glance={hover} {dark} /></div>
	{/if}

	{#if mounted && years.length && !(panel && !wide) && !(!wide && (record || several.length))}
		<div class="years glass">
			<button class="button icon" aria-label={playing ? 'Stop' : 'Play the trips'} disabled={!journeys.length} onclick={() => (playing ? stop() : play())}>
				{@render symbol(playing ? 'M8.500 6v12M15.500 6v12' : 'M8.500 5.500v13L18.500 12Z')}
			</button>
			<div class="list" role="group" aria-label="Year">
				{#each ['', ...years.toReversed()] as value (value)}
					<button aria-pressed={year === value} onclick={() => setYear(value)}>{value || 'All'}</button>
				{/each}
			</div>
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
	/* What floats. While the map moves, the blur would be drawn again for each picture, so the panels are solid then. */
	.stage :is(.find, .found, .side, .sheet, .hover, .years, .zoom) {
		position: absolute;
		border-radius: 1.5rem;
		background: var(--glass);
		box-shadow: var(--shadow);
	}
	.stage :is(.found, .side, .sheet, .hover) {
		background: light-dark(rgb(250 253 253 / 0.86), rgb(14 24 29 / 0.86));
	}
	.stage.moving .glass {
		-webkit-backdrop-filter: none;
		backdrop-filter: none;
		background: var(--glass-strong);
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
		width: 2.75rem;
		min-height: 2.75rem;
		color: var(--text);
	}
	.find [aria-expanded='true'] {
		background: var(--control);
		color: var(--accent);
	}
	.stage .found {
		inset: calc(100% + 0.5rem) 0 auto;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		padding: 0.375rem;
		background: var(--glass-strong);
	}
	.stage .found.none {
		display: none;
	}
	.found button {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
		min-height: 2.75rem;
		padding: 0.625rem 0.75rem;
		border: 0;
		border-radius: 1.125rem;
		background: none;
		text-align: left;
		cursor: pointer;
	}
	.found :is([aria-selected='true'], button:hover) {
		background: var(--fill);
	}
	.found strong {
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		font-weight: 600;
	}
	.found small {
		flex: none;
		max-width: 50%;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		color: var(--muted);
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
		max-width: 19rem;
		padding: 0.6875rem 1rem 0.6875rem 0.75rem;
		border-radius: 1.25rem;
		transform: translate(1.375rem, -50%);
		pointer-events: none;
		animation: appear 140ms 90ms backwards;
	}
	.stage .hover.left {
		transform: translate(calc(-100% - 1.375rem), -50%);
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
	.years .list {
		display: flex;
		min-width: 0;
		overflow-x: auto;
		overscroll-behavior: contain;
		scrollbar-width: none;
		border-radius: 2rem;
	}
	.years .list button {
		flex: none;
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
		.head,
		.stage .side {
			right: auto;
			width: 20.5rem;
		}
		.stage .side {
			top: calc(env(safe-area-inset-top) + var(--gap) + 3.875rem);
			bottom: auto;
			max-height: calc(100% - 3.875rem - 2 * var(--gap));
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
			max-width: 26rem;
			translate: -50%;
		}
		.years > .button,
		.years .list button {
			min-width: 2.5rem;
			min-height: 2.5rem;
		}
		/* Beside the details. */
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
